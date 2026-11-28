#!/usr/bin/env bash
# pd-doctor.sh — the FASTEST possible "can this APK even run?" check.
#
# Uses PenguDroid's own `doctor` (manifest + ABI + lib-load + graphics/audio
# probe) and `info`. Typical time: ~2 s. No runtime boot, no sway, no frames.
#
# This is the check to run BEFORE pd-fast.sh. If doctor says "runs on ART",
# you know a launch is worth it. If it says an ABI is missing or no lib is
# loadable, fix that first — you just saved a full boot.
#
# Usage: pd-doctor.sh <app.apk>
set -euo pipefail

case "${1:-}" in -h|--help) sed -n '2,12p' "$0"; exit 0;; esac
APK="${1:?usage: pd-doctor.sh app.apk}"
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/pd-common.sh"

# BUGFIX (naive space): this used to assume the AppImage and the `pengu` user
# already existed, so the "run the static rung first" order died instantly on a
# fresh machine with "AppImage not found". Only pd-fast.sh bootstrapped. Now the
# doctor bootstraps what it needs (user + AppImage) and stays cheap: it does NOT
# pull the runtime, because inspecting an APK doesn't need a boot.
ensure_user
ensure_appimage

[ -f "$APK" ] || { echo "no such APK: $APK"; exit 1; }

# doctor needs the user's cache (the runtime tree). Run as the app user.
echo "== pengudroid doctor $APK =="
sudo -u "$PENGU_USER" env HOME="$PENGHOME" "$APPIMAGE" --cli doctor "$APK"
echo
echo "== pengudroid info $APK =="
sudo -u "$PENGU_USER" env HOME="$PENGHOME" "$APPIMAGE" --cli info "$APK" 2>&1 | sed -n '1,20p'

echo
echo "== per-lib bionic import coverage (catches missing host deps early) =="
# deps needs the extracted .so files; use the bundled ones if a source tree exists.
for so in $(find app/src/main/jniLibs -name '*.so' 2>/dev/null | head -4); do
  echo "-- $so"
  sudo -u "$PENGU_USER" env HOME="$PENGHOME" "$APPIMAGE" --cli deps "$so" 2>&1 | tail -8 || true
done
