#!/usr/bin/env bash
# pd-deps-bisect.sh — prove a dependency fix with the RESOLVED classpath.
#
# Why this exists: "the pin fixed it" is a claim, not evidence. This script shows
# what a module ACTUALLY resolves for one coordinate, so you can see a transitive
# version win/lose, then re-check after toggling the pin. Pair it with a runtime
# probe (see docs/HARNESS-PITFALLS.md §6–7) for a real before/after.
#
# Usage:
#   pd-deps-bisect.sh <gradle-project-dir> <configuration> <coordinate>
#   pd-deps-bisect.sh . debugRuntimeClasspath androidx.fragment:fragment
#
# Examples:
#   pd-deps-bisect.sh . debugRuntimeClasspath androidx.fragment:fragment
#   pd-deps-bisect.sh . releaseRuntimeClasspath androidx.activity:activity
#
# Output: the winning version(s) and every resolution step (`X -> Y`).
set -uo pipefail

case "${1:-}" in -h|--help) sed -n '2,20p' "$0"; exit 0;; esac

PROJ="${1:?usage: pd-deps-bisect.sh <project-dir> <configuration> <coordinate>}"
CONF="${2:?configuration, e.g. debugRuntimeClasspath}"
COORD="${3:?coordinate, e.g. androidx.fragment:fragment}"

[ -d "$PROJ" ] || { echo "no such dir: $PROJ" >&2; exit 2; }
[ -x "$PROJ/gradlew" ] || { echo "no ./gradlew in $PROJ" >&2; exit 2; }

cd "$PROJ" || exit 2
: "${JAVA_HOME:=/usr/lib/jvm/java-17-openjdk-amd64}"; export JAVA_HOME
: "${ANDROID_HOME:=/opt/android-sdk}"; export ANDROID_HOME

# Find a module that reports runtime dependencies. Try the common Android app
# module names first, then fall back to any module that answers.
MODULES="${PD_MODULE:-} ui app"
echo "== resolution of ${COORD} in ${CONF} =="
RAW=""
for m in $MODULES; do
  RAW="$(./gradlew -q "${m}:dependencies" --configuration "$CONF" 2>/dev/null)" && [ -n "$RAW" ] && break
done
if [ -z "$RAW" ]; then
  echo "could not read dependencies. Pass a module with PD_MODULE=<module>, e.g." >&2
  echo "  PD_MODULE=app $0 $PROJ $CONF $COORD" >&2
  exit 1
fi

echo "$RAW" | grep -E "${COORD}:" | sort -u

echo
WINNER="$(echo "$RAW" | grep -oE "${COORD}:[0-9][^ ]*" | sort -u | tail -1)"
echo "== winning version: ${WINNER:-<none>} =="
echo
echo "next: build BOTH (pin in / pin out) and run the SAME runtime probe on each,"
echo "      then diff the result. Only then say the fix works."
echo "      see docs/HARNESS-PITFALLS.md §6 (A/B) and §7 (crash probe)."
