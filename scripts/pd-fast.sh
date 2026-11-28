#!/usr/bin/env bash
# pd-fast.sh — one-shot: bring up PenguDroid headless and capture an app's first screens.
#
# This is the "fast path". It does in ONE command what takes ~10 manual steps:
#   install (cached) -> runtime (cached) -> sway -> launch -> wait -> screenshot -> OCR
#
# Usage:
#   pd-fast.sh /path/to/app.apk [--tabs 0,1,2,3] [--out /tmp/shots] [--tab-key tab] [--tab-file <path-to-prefs.xml>]
#
# Env:
#   APPIMAGE       path to PenduDroid AppImage (auto-downloaded if missing)
#   RUNTIME_CACHE  where the ~2.3 GB runtime cache lives (default ~pengu/.cache/pengudroid)
#   MODE           headless output size (default 720x1280 — what the gleshim
#                  actually reports; setting it larger does NOT raise resolution)
#   WAIT_FIRST     seconds to wait for the first frame (default 45)
#   SKIP_INSTALL   1 = AppImage+runtime already present, don't touch
set -euo pipefail

case "${1:-}" in -h|--help) sed -n '2,17p' "$0"; exit 0;; esac
APK="${1:?usage: pd-fast.sh <app.apk> --tabs 0,1,2,3 --out DIR}"
shift || true
TABS="0"
OUT="/tmp/shots"
TAB_KEY="tab"
TAB_FILE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tabs) TABS="$2"; shift 2;;
    --out)  OUT="$2";  shift 2;;
    --tab-key) TAB_KEY="$2"; shift 2;;
    --tab-file) TAB_FILE="$2"; shift 2;;
    *) echo "unknown arg: $1" >&2; exit 2;;
  esac
done

APPIMAGE="${APPIMAGE:-/opt/pengudroid/PenguDroid-0.3.0-x86_64.AppImage}"
PENGHOME="${PENGHOME:-/home/pengu}"
PENGU_USER="${PENGU_USER:-pengu}"
XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/xdg-pengu}"
WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-1}"
MODE="${MODE:-720x1280}"
WAIT_FIRST="${WAIT_FIRST:-45}"
SKIP_INSTALL="${SKIP_INSTALL:-0}"
HERE="$(cd "$(dirname "$0")" && pwd)"

log(){ echo "[pd-fast] $*"; }

# ---------------------------------------------------------------- 0. deps
# BUGFIX: tesseract was used for OCR but never checked for. If it was missing,
# the .txt proof file came out EMPTY while the run looked "successful".
need(){ command -v "$1" >/dev/null 2>&1 || { log "installing deps (missing $1)"; \
  DEBIAN_FRONTEND=noninteractive apt-get update -qq && \
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq sway grim wlr-randr mesa-utils \
    libegl1 libgles2 imagemagick tesseract-ocr curl unzip >/dev/null; }; }
need sway; need convert; need curl; need tesseract

# ---------------------------------------------------------------- 1. user
if ! id "$PENGU_USER" >/dev/null 2>&1; then
  log "creating non-root user $PENGU_USER"
  useradd -m -s /bin/bash "$PENGU_USER"
fi

# ---------------------------------------------------------------- 2. AppImage (cached)
if [ "$SKIP_INSTALL" != "1" ] && [ ! -x "$APPIMAGE" ]; then
  log "downloading PenguDroid 0.3.0 AppImage (~446 MB, cached after this)"
  mkdir -p "$(dirname "$APPIMAGE")"
  # BUGFIX: verify the pinned SHA-256. A truncated/corrupt 446 MB download
  # otherwise fails much later with a confusing exec error. --retry survives
  # the release-asset redirect dropping a connection.
  EXPECT_SHA="dc3fa8c18b305dec2ecc256ad7ec68fd1f210c0501e14eafc8bbddbb11bef064"
  curl -L --fail --retry 3 --retry-delay 2 -o "$APPIMAGE.tmp" \
    https://github.com/denizomer10/PenguDroid/releases/download/v0.3.0/PenguDroid-0.3.0-x86_64.AppImage
  GOT_SHA="$(sha256sum "$APPIMAGE.tmp" | awk '{print $1}')"
  if [ "$GOT_SHA" != "$EXPECT_SHA" ]; then
    log "SHA-256 MISMATCH on AppImage: got $GOT_SHA want $EXPECT_SHA"
    rm -f "$APPIMAGE.tmp"; exit 1
  fi
  log "AppImage SHA-256 verified"
  mv "$APPIMAGE.tmp" "$APPIMAGE"; chmod +x "$APPIMAGE"
fi
[ -x "$APPIMAGE" ] || { log "AppImage not executable: $APPIMAGE"; exit 1; }

# ---------------------------------------------------------------- 3. runtime (cached)
if [ "$SKIP_INSTALL" != "1" ]; then
  if ! sudo -u "$PENGU_USER" env HOME="$PENGHOME" "$APPIMAGE" --cli runtime --status 2>/dev/null | grep -qi 'runtime:'; then
    log "preparing runtime (~1 GB download + ~1.3 GB AppImage extract = ~2.3 GB cache, one-time) — this is the slow part"
    sudo -u "$PENGU_USER" env HOME="$PENGHOME" "$APPIMAGE" --cli runtime --download
  else
    log "runtime already present (skipping ~2.3 GB cache)"
  fi
fi

# ---------------------------------------------------------------- 4. sway (idempotent)
PIDS=$(pgrep -u "$PENGU_USER" -x sway 2>/dev/null || true)
if [ -z "$PIDS" ]; then
  log "starting headless sway ($WAYLAND_DISPLAY)"
  sudo -u "$PENGU_USER" bash -c "
    export XDG_RUNTIME_DIR='$XDG_RUNTIME_DIR'
    mkdir -p \"\$XDG_RUNTIME_DIR\" && chmod 700 \"\$XDG_RUNTIME_DIR\"
    cat > /tmp/sway.conf <<EOF
output * bg #1b1b1f solid_color
default_border none
default_floating_border none
font pango:DejaVu Sans 10
EOF
    WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
      setsid sway -c /tmp/sway.conf > /tmp/sway.log 2>&1 < /dev/null &
  "
  sleep 5
  sudo -u "$PENGU_USER" bash -c "export XDG_RUNTIME_DIR='$XDG_RUNTIME_DIR' WAYLAND_DISPLAY='$WAYLAND_DISPLAY'; wlr-randr --output HEADLESS-1 --custom-mode '$MODE'" 2>/dev/null || true
fi

# ---------------------------------------------------------------- 5. stage APK read-only
# ART REFUSES writable APKs. This is pitfall #2 and it costs a whole launch cycle.
mkdir -p /opt/apks
STAGED="/opt/apks/$(basename "$APK")"
if [ "$(readlink -f "$APK")" != "$(readlink -f "$STAGED" 2>/dev/null)" ]; then
  cp -f "$APK" "$STAGED"
fi
chmod 444 "$STAGED"

# ---------------------------------------------------------------- 6. screenshot helper
# BUGFIX (big): every launch/`kill -9` leaves a /tmp/pengudroid-art-* dir of
# ~393 MB behind. Across many runs that silently fills /tmp and the NEXT boot
# fails for no obvious reason. Reap stale ones before each launch.
reap(){ for d in /tmp/pengudroid-art-*; do
          [ -d "$d" ] || continue
          # skip any dir a live pengudroid still holds open
          if ! lsof +D "$d" >/dev/null 2>&1; then rm -rf "$d" 2>/dev/null || true; fi
        done; rm -rf /tmp/pengudroid-libs/* 2>/dev/null || true; }

# BUGFIX (crash-on-launch leak): kill the current launch WITHOUT self-matching,
# then reap. Used both on the happy path and on failure.
stop_launch(){
  for p in $(pgrep -u "$PENGU_USER" -f "AppImage --cli" 2>/dev/null || true); do
    kill -9 "$p" 2>/dev/null || true
  done
  wait 2>/dev/null || true   # reap the "Killed" job notice so output stays clean
  sleep 1
  reap
}

# BUGFIX (crash-on-launch leak): if the app crashes before any frame, shot()
# returns 1 and `set -e` used to abort the script BEFORE the final kill+reap,
# leaking a live launch process holding a 393 MB /tmp/pengudroid-art-* dir.
# A trap on EXIT guarantees cleanup on every path, success or failure.
trap stop_launch EXIT
reap

shot(){
  local tab="$1" name="$2"
  if [ -n "$TAB_FILE" ] && [ -f "$TAB_FILE" ]; then
    sed -i "s/name=\"$TAB_KEY\" value=\"[0-9]*\"/name=\"$TAB_KEY\" value=\"$tab\"/" "$TAB_FILE" || true
  fi
  # kill previous launch (safe: no self-match, match by appimage argv)
  stop_launch
  sleep 1
  rm -rf "$OUT/frames"; mkdir -p "$OUT/frames"
  # the app runs as the app user, so the frame-dump dir MUST be writable by it
  chown -R "$PENGU_USER" "$OUT" 2>/dev/null || true
  chmod -R 777 "$OUT" 2>/dev/null || true
  sudo -u "$PENGU_USER" bash -c "
    export HOME='$PENGHOME' XDG_RUNTIME_DIR='$XDG_RUNTIME_DIR' WAYLAND_DISPLAY='$WAYLAND_DISPLAY'
    export LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe
    export PENGUDROID_DUMP_FRAME='$OUT/frames/frame.ppm' PENGUDROID_DUMP_FRAME_EVERY=3
    cd '$(dirname "$APPIMAGE")'
    exec setsid './$(basename "$APPIMAGE")' --cli launch '$STAGED'
  " > "$OUT/launch-$name.log" 2>&1 &
  LAUNCH_PID=$!
  disown "$LAUNCH_PID" 2>/dev/null || true   # we kill it ourselves; suppress "Killed" notices
  # wait for first frame
  local i f
  for i in $(seq 1 "$WAIT_FIRST"); do
    f=$(ls -t "$OUT"/frames/*.ppm 2>/dev/null | head -1 || true)
    [ -n "$f" ] && break
    sleep 1
  done
  # let it settle a few seconds so the frame is the final UI, not a splash
  sleep 5
  f=$(ls -t "$OUT"/frames/*.ppm 2>/dev/null | head -1 || true)
  if [ -z "$f" ]; then
    log "NO FRAME for $name (check $OUT/launch-$name.log)"
    stop_launch   # crash-on-launch: release the 393 MB art dir before bailing
    return 1
  fi
  convert "$f" "$OUT/$name.png"
  log "shot: $OUT/$name.png"
  # OCR is the PROOF artifact (e.g. a string only reachable after native init).
  # BUGFIX: warn loudly instead of silently writing an empty proof file.
  if ! tesseract "$OUT/$name.png" stdout 2>/dev/null | grep -vE '^\s*$' | sed 's/^/    /' > "$OUT/$name.txt"; then
    log "WARN: OCR failed for $name (tesseract error) — .txt proof is empty"
  elif [ ! -s "$OUT/$name.txt" ]; then
    log "WARN: OCR produced no text for $name — .txt proof is empty"
  fi
}

# ---------------------------------------------------------------- 7. drive tabs
mkdir -p "$OUT"
IFS=',' read -ra TABARR <<< "$TABS"
for i in "${!TABARR[@]}"; do
  shot "${TABARR[$i]}" "tab${TABARR[$i]}"
done
# leave the app running with the first tab, or stop? stop to be clean.
stop_launch

log "done. screenshots in $OUT"
log "grep for native errors:  grep -iE 'UnsatisfiedLink|No implementation|ClassCast|FATAL' $OUT/launch-*.log"
