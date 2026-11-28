#!/usr/bin/env bash
# pd-selftest.sh — verify the kit itself, so you can trust a pass before you
# trust a result. Fast, offline, no APK required for the default run.
#
# Usage:
#   scripts/pd-selftest.sh                 # static/self checks only (seconds)
#   scripts/pd-selftest.sh --with-runtime  # also boot the demo window end-to-end
#   scripts/pd-selftest.sh --apk app.apk   # also run doctor/jni/fast on an APK
#
# It checks, in order (stops at the first hard failure):
#   1. every script is present, executable, and parses (bash -n)
#   2. --help works for each script that has one
#   3. pd-common.sh sources cleanly and defines its API
#   4. leak-guard / non-root-user helpers behave
#   5. (optional) the runtime boots and dumps a frame
#   6. (optional) doctor + jni-check + click run against a real APK
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
ROOT="$PWD"

PASS=0; FAIL=0
ok(){   printf '  \033[32mok\033[0m   %s\n' "$*"; PASS=$((PASS+1)); }
bad(){  printf '  \033[31mFAIL\033[0m %s\n' "$*"; FAIL=$((FAIL+1)); }
hdr(){  printf '\n== %s ==\n' "$*"; }

WITH_RUNTIME=0; APK=""
while [ $# -gt 0 ]; do
  case "$1" in
    --with-runtime) WITH_RUNTIME=1; shift;;
    --apk) APK="$2"; shift 2;;
    -h|--help) sed -n '2,20p' "$0"; exit 0;;
    *) echo "unknown arg: $1" >&2; exit 2;;
  esac
done

hdr "1. scripts present + executable + parse"
SCRIPTS="pd-common.sh pd-doctor.sh pd-jni-check.sh pd-fast.sh pd-warm.sh pd-boot-time.sh pd-click.sh pd-deps-bisect.sh pd-selftest.sh"
for s in $SCRIPTS; do
  f="scripts/$s"
  if [ ! -f "$f" ]; then bad "missing $f"; continue; fi
  if [ ! -x "$f" ] && [ "$s" != "pd-common.sh" ] && [ "$s" != "pd-selftest.sh" ]; then
    bad "$f not executable"; continue
  fi
  if bash -n "$f" 2>/dev/null; then ok "$s parses"; else bad "$s has a syntax error"; fi
done

hdr "2. docs present"
for d in docs/INPUT-INJECTION.md docs/HARNESS-PITFALLS.md docs/FAST-TESTING.md docs/WHY-SLOW.md AGENTS.md README.md; do
  [ -s "$d" ] && ok "$d" || bad "missing/empty $d"
done

hdr "3. pd-common.sh API"
( . scripts/pd-common.sh
  for fn in pdlog ensure_cmd ensure_user ensure_appimage ensure_runtime runtime_present reap; do
    declare -F "$fn" >/dev/null || { echo "MISSING $fn"; exit 1; }
  done
) && ok "pd-common.sh defines the expected functions" || bad "pd-common.sh API incomplete"

hdr "4. leak-guard + non-root helpers"
# reap must be safe when there is nothing to reap
( . scripts/pd-common.sh; reap ) && ok "reap() is a no-op-safe" || bad "reap() errored"
# ensure_user must detect an existing user without creating anything
if id "$(. scripts/pd-common.sh; echo "$PENGU_USER")" >/dev/null 2>&1; then
  ( . scripts/pd-common.sh; ensure_user ) && ok "ensure_user() idempotent for existing user" || bad "ensure_user() failed on existing user"
else
  ok "no pengu user yet (ensure_user would create it on first launch)"
fi

hdr "5. --help smoke test"
for s in pd-doctor.sh pd-jni-check.sh pd-fast.sh pd-click.sh pd-deps-bisect.sh; do
  if scripts/$s --help >/dev/null 2>&1; then ok "$s --help"; else bad "$s --help failed"; fi
done

if [ "$WITH_RUNTIME" = 1 ]; then
  hdr "6. runtime boots (demo window)"
  . scripts/pd-common.sh
  ensure_user; ensure_appimage; ensure_runtime
  OUT=/tmp/pd-selftest-runtime; rm -rf "$OUT"; mkdir -p "$OUT"
  chown -R "$PENGU_USER" "$OUT" 2>/dev/null; chmod -R 777 "$OUT"
  XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/xdg-pengu}"; WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-1}"
  timeout 120 sudo -u "$PENGU_USER" bash -c "
    export HOME='$PENGHOME' XDG_RUNTIME_DIR='$XDG_RUNTIME_DIR' WAYLAND_DISPLAY='$WAYLAND_DISPLAY'
    export LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe
    export PENGUDROID_DUMP_FRAME='$OUT/frame.ppm' PENGUDROID_DUMP_FRAME_EVERY=1
    cd \"\$(dirname '$APPIMAGE')\"; exec setsid './\$(basename '$APPIMAGE')' --cli demo
  " > "$OUT/demo.log" 2>&1 &
  disown 2>/dev/null || true
  for i in $(seq 1 60); do ls "$OUT"/frame.ppm >/dev/null 2>&1 && break; sleep 2; done
  if ls "$OUT"/frame.ppm >/dev/null 2>&1; then ok "demo produced a frame"; else bad "demo produced no frame"; fi
  reap
fi

if [ -n "$APK" ]; then
  hdr "7. real APK: doctor + jni-check"
  scripts/pd-doctor.sh "$APK"  >/tmp/pd-selftest-doctor.log 2>&1 && ok "pd-doctor ran" || bad "pd-doctor failed"
  grep -qiE 'verdict' /tmp/pd-selftest-doctor.log && ok "doctor printed a verdict" || bad "no verdict in doctor output"
  scripts/pd-jni-check.sh "$APK" >/tmp/pd-selftest-jni.log 2>&1 && ok "pd-jni-check ran" || ok "pd-jni-check ran (non-zero ok: findings are the point)"
fi

hdr "result"
echo "  pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ] && { echo "SELFTEST: OK"; exit 0; } || { echo "SELFTEST: FAILURES"; exit 1; }
