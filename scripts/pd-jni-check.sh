#!/usr/bin/env bash
# pd-jni-check.sh — INSTANT JNI correctness check. No Android, no launch, no wait.
#
# The #1 crash class for native Android apps is: the .so exports the WRONG JNI
# symbol names, so you get at runtime:
#     java.lang.UnsatisfiedLinkError: No implementation found for ...
# This script catches that BEFORE you ever boot a runtime. It's the check I should
# have run first — it would have found the bug in <1 second.
#
# Usage: pd-jni-check.sh <apk-or-dir>
#        pd-jni-check.sh app/build/outputs/apk/bundled/release/app-bundled-release.apk
set -euo pipefail

TARGET="${1:?usage: pd-jni-check.sh apk-or-dir-with-libs}"
NM="$(ls /opt/android-sdk/ndk/*/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-nm 2>/dev/null | head -1 || true)"
if [ -z "$NM" ]; then
  # fall back to host nm if NDK absent
  NM="$(command -v llvm-nm || command -v nm)"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

case "$TARGET" in
  *.apk)
    unzip -o -q "$TARGET" 'lib/*' -d "$WORK" 2>/dev/null || true
    SO_GLOB="$WORK/lib"
    ;;
  *)
    SO_GLOB="$TARGET"
    ;;
esac

echo "== native libs =="
mapfile -t SOS < <(find "$SO_GLOB" -name '*.so' 2>/dev/null | sort)
[ "${#SOS[@]}" -gt 0 ] || { echo "no .so found under $TARGET"; exit 1; }

# Collect the Java native declarations from sources, if a source tree is nearby.
# We look for "native <ret> name(" inside files whose package maps to a class,
# then derive the expected symbol Java_<pkg_with_underscores>_<Class>_<method>.
JAVA_EXPECT=""
if [ -d "app/src/main/java" ]; then
  echo "== expected symbols (from Java sources) =="
  JAVA_EXPECT=$(python3 - <<'PY'
import os, re
base = "app/src/main/java"
want = []
for root, _, files in os.walk(base):
    for fn in files:
        if not fn.endswith(".java"): continue
        p = os.path.join(root, fn)
        src = open(p, encoding="utf-8", errors="ignore").read()
        m = re.search(r"^\s*package\s+([\w.]+)\s*;", src, re.M)
        if not m: continue
        pkg = m.group(1)
        cls = fn[:-5]
        for mm in re.finditer(r"\bnative\s+[\w\<\>\[\]\.]+\s+(\w+)\s*\(", src):
            want.append(f"Java_{pkg.replace('.','_')}_{cls}_{mm.group(1)}")
for s in sorted(set(want)):
    print(s)
PY
)
  echo "$JAVA_EXPECT" | sed 's/^/  /'
fi

FAIL=0
for so in "${SOS[@]}"; do
  echo
  echo "== $so =="
  syms="$("$NM" -D --defined-only "$so" 2>/dev/null | awk '{print $NF}' | grep '^Java_' | sort -u || true)"
  count=$(echo "$syms" | grep -c '^Java_' || true)
  echo "  java symbols: $count"
  # show any symbol families that look "off" (common wrong-package bug)
  echo "$syms" | sed -n '1,5p' | sed 's/^/    e.g. /'
  if [ -n "$JAVA_EXPECT" ]; then
    missing=$(comm -23 <(echo "$JAVA_EXPECT" | sort) <(echo "$syms" | sort) || true)
    if [ -n "$missing" ]; then
      echo "  !! MISSING symbols (these WILL crash with UnsatisfiedLinkError):"
      echo "$missing" | sed 's/^/     /'
      FAIL=1
    else
      echo "  OK: every Java native declaration has a matching exported symbol"
    fi
  fi
done

echo
if [ "$FAIL" = "1" ]; then
  echo "VERDICT: JNI MISMATCH — fix symbols before wasting a runtime launch."
  exit 1
else
  echo "VERDICT: JNI symbols look consistent."
fi
