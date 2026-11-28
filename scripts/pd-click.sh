#!/usr/bin/env bash
# pd-click.sh — inject a REAL pointer click into a headless PenguDroid app.
#
# Why this exists: `pengudroid tap` uses kernel uinput, which is absent in most
# headless containers (`/dev/uinput` missing, user not in the `input` group), so
# it silently no-ops. The guest apphost CAN inject real MotionEvents, driven by
# PENGUDROID_SYNTH_CLICK / PENGUDROID_CLICK_TEXT. This wraps that correctly.
#
# Usage:
#   pd-click.sh <app.apk> --x 360 --y 856 [--delay-ms 40000] [--wait 60] [--out DIR]
#   pd-click.sh <app.apk> --text "شروع"       [--wait 60] [--out DIR]
#   pd-click.sh <app.apk> --probe             # just dump the view tree (PROBE_VIEWS=1)
#
# It launches the app with the synth env, waits for the first frame (or --wait),
# snapshots before/after, and greps the launch log for the injection trace so you
# can tell "clicked the wrong/early screen" from "didn't click at all".
#
# Exit: 0 if a synthetic click was observed in the log, 1 otherwise.
#
# Env: APPIMAGE, PENGU_USER, PENGHOME, XDG_RUNTIME_DIR, WAYLAND_DISPLAY (see pd-common.sh)
set -uo pipefail
. "$(dirname "$0")/pd-common.sh"

APP=""; X=""; Y=""; TEXT=""; PROBE=0; DELAY=""; WAIT=60; OUT="/tmp/pd-click"
while [ $# -gt 0 ]; do
  case "$1" in
    --x) X="$2"; shift 2;;
    --y) Y="$2"; shift 2;;
    --text) TEXT="$2"; shift 2;;
    --delay-ms) DELAY="$2"; shift 2;;
    --wait) WAIT="$2"; shift 2;;
    --out) OUT="$2"; shift 2;;
    --probe) PROBE=1; shift;;
    -h|--help) sed -n '2,25p' "$0"; exit 0;;
    *) [ -z "$APP" ] && APP="$1"; shift;;
  esac
done
[ -n "$APP" ] || { pdlog "usage: pd-click.sh <app.apk> (--x N --y N | --text S | --probe)"; exit 2; }
[ -f "$APP" ] || { pdlog "no such APK: $APP"; exit 2; }
if [ "$PROBE" = 0 ] && [ -z "$TEXT" ] && { [ -z "$X" ] || [ -z "$Y" ]; }; then
  pdlog "need --x AND --y, or --text, or --probe"; exit 2
fi

ensure_user || exit 1
ensure_appimage || exit 1
ensure_runtime || exit 1
reap

WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-1}"
XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/xdg-pengu}"

rm -rf "$OUT"; mkdir -p "$OUT/frames"
chown -R "$PENGU_USER" "$OUT" 2>/dev/null || true
chmod -R 777 "$OUT" 2>/dev/null || true

# stage read-only (ART rejects writable APKs)
STAGED="/opt/apks/$(basename "$APP")"
mkdir -p /opt/apks; cp -f "$APP" "$STAGED"; chmod 444 "$STAGED"

# build the synth env block
ENVBLOCK=""
[ -n "$TEXT" ] && ENVBLOCK="$ENVBLOCK
  export PENGUDROID_CLICK_TEXT='$TEXT'"
[ -n "$X" ] && [ -n "$Y" ] && ENVBLOCK="$ENVBLOCK
  export PENGUDROID_SYNTH_CLICK='$X,$Y'"
[ "$PROBE" = 1 ] && ENVBLOCK="$ENVBLOCK
  export PENGUDROID_PROBE_VIEWS=1"
[ -n "$DELAY" ] && ENVBLOCK="$ENVBLOCK
  export PENGUDROID_PROBE_DELAY='$DELAY'"
ENVBLOCK="$ENVBLOCK
  export PENGUDROID_TRACE_INPUT=1"

pdlog "launching $STAGED (text='${TEXT:--}' click='${X:-},${Y:-}' probe=$PROBE)"
sudo -u "$PENGU_USER" bash -c "
  export HOME='$PENGHOME' XDG_RUNTIME_DIR='$XDG_RUNTIME_DIR' WAYLAND_DISPLAY='$WAYLAND_DISPLAY'
  export LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe
  export PENGUDROID_DUMP_FRAME='$OUT/frames/frame.ppm' PENGUDROID_DUMP_FRAME_EVERY=1
  $ENVBLOCK
  cd \"\$(dirname '$APPIMAGE')\"; exec setsid './\$(basename '$APPIMAGE')' --cli launch '$STAGED'
" > "$OUT/launch.log" 2>&1 &
disown 2>/dev/null || true

# wait for the first frame (means the app rendered something)
t=0
while [ "$t" -lt "$WAIT" ]; do
  ls "$OUT"/frames/*.ppm >/dev/null 2>&1 && break
  sleep 1; t=$((t+1))
done
snap(){ local f; f=$(ls -t "$OUT"/frames/*.ppm 2>/dev/null | head -1); [ -n "$f" ] || return 1
  cp "$f" "$OUT/$1.ppm"; convert "$OUT/$1.ppm" "$OUT/$1.png" 2>/dev/null || true; }
snap before

# give the injection a moment, then snapshot after
sleep 6
snap after

echo "--- injection trace ---"
grep -aE "synthetic (click|action)|click-text|input pump: reached" "$OUT/launch.log" || echo "(no injection trace — app never reached the click stage)"

# reap the guest tree (no self-match)
for p in $(pgrep -u "$PENGU_USER" -f "cache/pengudroid/appimage/.*/pengudroid" 2>/dev/null); do
  grep -aq pengudroid-daemon "/proc/$p/cmdline" 2>/dev/null && continue
  kill -9 "$p" 2>/dev/null || true
done

if grep -aqE "synthetic action=.*root\(s\)|apphost: synthetic click|apphost: click-text" "$OUT/launch.log"; then
  echo "pd-click: a synthetic click reached the app (see before/after PNGs in $OUT)"
  exit 0
else
  echo "pd-click: NO synthetic click reached the app"
  exit 1
fi
