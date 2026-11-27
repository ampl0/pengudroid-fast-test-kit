#!/usr/bin/env bash
# pd-boot-time.sh — measure how long an app takes to BOOT here, stage by stage.
#
# Why this exists: pd-fast.sh answers "does it render?" and prints one number
# (whole-run wall clock). That number hides the thing you actually want when
# tuning or comparing apps: TIME TO FIRST FRAME (TTFF) — how long the guest
# runtime takes to bring itself up and hand the app a drawing surface.
#
# This script launches the app exactly like pd-fast.sh (same env, same cached
# AppImage/runtime) but instead of waiting for a frame it tails the launch log
# and timestamps every known boot stage as it appears, then reports the deltas.
#
# Stages it times (whichever ones the runtime emits):
#   0.000  launch            the AppImage --cli process starts
#   ...    art-libs ready    guest libs materialised (I/O-heavy, ~393 MB dir)
#   ...    guest bootstrap   ART guest loader has run
#   ...    main Looper       apphost has a running main thread
#   ...    ActivityThread    ActivityThread.attach() done
#   ...    activity host      the activity host is ready to run activities
#   ...    first frame       PENGUDROID_DUMP_FRAME wrote its first PPM  == TTFF
#
# Usage:
#   pd-boot-time.sh /path/to/app.apk [--name label] [--timeout 90]
#
# Env: same as pd-fast.sh (APPIMAGE, PENGHOME, PENGU_USER, MODE, SKIP_INSTALL)
set -euo pipefail

APK="${1:?usage: pd-boot-time.sh <app.apk> [--name label] [--timeout N]}"
shift || true
NAME=""
TIMEOUT=90
while [ $# -gt 0 ]; do
  case "$1" in
    --name) NAME="$2"; shift 2;;
    --timeout) TIMEOUT="$2"; shift 2;;
    *) echo "unknown arg: $1" >&2; exit 2;;
  esac
done
[ -n "$NAME" ] || NAME="$(basename "$APK" .apk)"

APPIMAGE="${APPIMAGE:-/opt/pengudroid/PenguDroid-0.3.0-x86_64.AppImage}"
PENGHOME="${PENGHOME:-/home/pengu}"
PENGU_USER="${PENGU_USER:-pengu}"
XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/xdg-pengu}"
WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-1}"
MODE="${MODE:-720x1280}"

OUT="/tmp/pd-boot-time"
FRAMES="$OUT/frames-$NAME"
LOG="$OUT/launch-$NAME.log"
mkdir -p "$OUT"

log(){ echo "[pd-boot] $*"; }

# ---------------------------------------------------------------- preconditions
# This script does NOT download anything: boot timing is only meaningful once the
# expensive one-time costs are already paid. Fail early with a clean message.
[ -x "$APPIMAGE" ] || { log "AppImage missing: $APPIMAGE (run pd-fast.sh once first to cache it)"; exit 1; }
command -v sway >/dev/null 2>&1 || { log "sway missing (run pd-fast.sh once first to install deps)"; exit 1; }
id "$PENGU_USER" >/dev/null 2>&1 || { log "user $PENGU_USER missing (run pd-fast.sh once first)"; exit 1; }

# ---------------------------------------------------------------- cleanup helpers
# Same leak guard as pd-fast.sh: a launch holds a ~393 MB /tmp/pengudroid-art-* dir.
reap(){ for d in /tmp/pengudroid-art-*; do
          [ -d "$d" ] || continue
          if ! lsof +D "$d" >/dev/null 2>&1; then rm -rf "$d" 2>/dev/null || true; fi
        done; rm -rf /tmp/pengudroid-libs/* 2>/dev/null || true; }
stop_launch(){
  for p in $(pgrep -u "$PENGU_USER" -f "AppImage --cli" 2>/dev/null || true); do
    kill -9 "$p" 2>/dev/null || true
  done
  wait 2>/dev/null || true
  sleep 1
  reap
}
trap stop_launch EXIT
reap

# ---------------------------------------------------------------- sway (idempotent)
if [ -z "$(pgrep -u "$PENGU_USER" -x sway 2>/dev/null || true)" ]; then
  log "starting headless sway ($WAYLAND_DISPLAY)"
  sudo -u "$PENGU_USER" bash -c "
    export XDG_RUNTIME_DIR='$XDG_RUNTIME_DIR'
    mkdir -p \"\$XDG_RUNTIME_DIR\" && chmod 700 \"\$XDG_RUNTIME_DIR\"
    WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
      setsid sway -c /tmp/sway.conf > /tmp/sway.log 2>&1 < /dev/null &
  "
  sleep 5
  sudo -u "$PENGU_USER" bash -c "export XDG_RUNTIME_DIR='$XDG_RUNTIME_DIR' WAYLAND_DISPLAY='$WAYLAND_DISPLAY'; wlr-randr --output HEADLESS-1 --custom-mode '$MODE'" 2>/dev/null || true
fi

# ---------------------------------------------------------------- stage APK
mkdir -p /opt/apks
STAGED="/opt/apks/$(basename "$APK")"
if [ "$(readlink -f "$APK")" != "$(readlink -f "$STAGED" 2>/dev/null)" ]; then cp -f "$APK" "$STAGED"; fi
chmod 444 "$STAGED"

# ---------------------------------------------------------------- launch + time
rm -rf "$FRAMES"; mkdir -p "$FRAMES"
chmod -R 777 "$OUT" 2>/dev/null || true

START=$(date +%s.%N)
: > "$LOG"
sudo -u "$PENGU_USER" bash -c "
  export HOME='$PENGHOME' XDG_RUNTIME_DIR='$XDG_RUNTIME_DIR' WAYLAND_DISPLAY='$WAYLAND_DISPLAY'
  export LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe
  export PENGUDROID_DUMP_FRAME='$FRAMES/frame.ppm' PENGUDROID_DUMP_FRAME_EVERY=1
  cd '$(dirname "$APPIMAGE")'
  exec setsid './$(basename "$APPIMAGE")' --cli launch '$STAGED'
" > "$LOG" 2>&1 &
LAUNCH_PID=$!
disown "$LAUNCH_PID" 2>/dev/null || true

# The log has no wall-clock prefix, and the launch runs detached, so we cannot
# post-process timestamps. Instead we poll: each stage is recorded the first
# time its marker shows up in the log. Poll interval 0.2 s keeps the error low
# relative to the multi-second stages we care about.
el(){ date +%s.%N; }
since(){ awk -v a="$1" -v b="$2" 'BEGIN{printf "%.2f", b-a}'; }

declare -A T=()
mark(){ # mark <key> <pattern>
  local key="$1" pat="$2"
  if [ -z "${T[$key]:-}" ] && grep -qE "$pat" "$LOG" 2>/dev/null; then
    T[$key]=$(since "$START" "$(el)")
  fi
}

DEADLINE=$(awk -v s="$START" -v t="$TIMEOUT" 'BEGIN{printf "%.3f", s+t}')
while :; do
  NOW=$(el)
  # stop early once we have the frame, or we hit the timeout
  if ls "$FRAMES"/*.ppm >/dev/null 2>&1; then T[frame]=$(since "$START" "$NOW"); break; fi
  if awk -v n="$NOW" -v d="$DEADLINE" 'BEGIN{exit !(n>=d)}'; then break; fi
  mark artlibs 'art: prepared [0-9]+ libraries'
  mark bootstrap 'guest bootstrap LD_LIBRARY_PATH'
  mark looper 'apphost: prepared the main Looper'
  mark attach 'apphost: ActivityThread attached'
  mark hostready 'apphost: activity host ready'
  sleep 0.2
done

TOTAL=$(since "$START" "$(el)")
have(){ [ -n "${T[$1]:-}" ]; }

# ---------------------------------------------------------------- report
echo
echo "boot timing — $NAME"
echo "  app      : $STAGED"
echo "  frames   : $FRAMES"
echo "  log      : $LOG"
echo
printf "  %-22s %8s %8s\n" "stage" "at(s)" "delta(s)"
printf "  %-22s %8s %8s\n" "----------------------" "--------" "--------"
prev=0
printf "  %-22s %8.2f %8.2f\n" "launch start" 0.00 0.00
row(){ # row <label> <key>
  local label="$1" key="$2"
  if have "$key"; then
    printf "  %-22s %8.2f %8.2f\n" "$label" "${T[$key]}" "$(awk -v a="$prev" -v b="${T[$key]}" 'BEGIN{print b-a}')"
    prev="${T[$key]}"
  else
    printf "  %-22s %8s %8s\n" "$label" "-" "-"
  fi
}
row "art-libs ready"      artlibs
row "guest bootstrap"     bootstrap
row "main Looper"         looper
row "ActivityThread"      attach
row "activity host ready" hostready
row "first frame (TTFF)"  frame
echo
if have frame; then
  printf "  %-22s %8.2f\n" "TIME TO FIRST FRAME" "${T[frame]}"
else
  printf "  %-22s %8s\n" "TIME TO FIRST FRAME" "none (>${TIMEOUT}s)"
fi
printf "  %-22s %8.2f\n" "total measured" "$TOTAL"

# also persist a machine-readable line so runs can be compared later
printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n" \
  "$NAME" "${T[artlibs]:--}" "${T[bootstrap]:--}" "${T[looper]:--}" \
  "${T[attach]:--}" "${T[hostready]:--}" "${T[frame]:--}" >> "$OUT/timings.tsv"

echo
echo "  appended to $OUT/timings.tsv"

stop_launch
