#!/usr/bin/env bash
# pd-common.sh — shared bootstrap for the PenguDroid fast-test scripts.
#
# Why this exists: in a truly fresh space only `pd-fast.sh` bootstrapped
# anything (AppImage download, runtime, the `pengu` user, deps). So the
# documented "run the static rung first" order was broken — `pd-doctor.sh`
# died instantly with "AppImage not found" on a clean machine. This library
# makes every rung able to stand on its own, paying the one-time costs only
# when they are actually missing.
#
# Source it, don't execute it:
#   . "$(dirname "$0")/pd-common.sh"
#
# Env (same names as pd-fast.sh):
#   APPIMAGE       path to the AppImage (downloaded+verified if missing)
#   PENGHOME       app user's home (default /home/pengu)
#   PENGU_USER     non-root user PenguDroid runs as (default pengu)
#   SKIP_INSTALL   1 = never download/install anything, fail instead

APPIMAGE="${APPIMAGE:-/opt/pengudroid/PenguDroid-0.3.0-x86_64.AppImage}"
PENGHOME="${PENGHOME:-/home/pengu}"
PENGU_USER="${PENGU_USER:-pengu}"
SKIP_INSTALL="${SKIP_INSTALL:-0}"
APPIMAGE_SHA="dc3fa8c18b305dec2ecc256ad7ec68fd1f210c0501e14eafc8bbddbb11bef064"
APPIMAGE_URL="https://github.com/denizomer10/PenguDroid/releases/download/v0.3.0/PenguDroid-0.3.0-x86_64.AppImage"

pdlog(){ echo "[pd] $*" >&2; }

# ---------------------------------------------------------------- deps
# ensure_cmd <cmd> [<apt package>] — install the package only if the command
# is missing. Prints a one-line notice so a naive run shows what it is paying.
ensure_cmd(){
  local cmd="$1" pkg="${2:-$1}"
  command -v "$cmd" >/dev/null 2>&1 && return 0
  [ "$SKIP_INSTALL" = "1" ] && { pdlog "missing '$cmd' and SKIP_INSTALL=1"; return 1; }
  pdlog "installing missing dep: $pkg"
  DEBIAN_FRONTEND=noninteractive apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$pkg" >/dev/null
  command -v "$cmd" >/dev/null 2>&1
}

# ---------------------------------------------------------------- user
# PenguDroid refuses to run as root; the launch + doctor both need this user.
ensure_user(){
  id "$PENGU_USER" >/dev/null 2>&1 && return 0
  [ "$SKIP_INSTALL" = "1" ] && { pdlog "user '$PENGU_USER' missing and SKIP_INSTALL=1"; return 1; }
  pdlog "creating non-root user $PENGU_USER"
  useradd -m -s /bin/bash "$PENGU_USER"
}

# ---------------------------------------------------------------- AppImage
# Download once, verify the pinned SHA-256, cache at $APPIMAGE. A truncated
# 446 MB download otherwise fails much later with a confusing exec error.
ensure_appimage(){
  [ -x "$APPIMAGE" ] && return 0
  [ "$SKIP_INSTALL" = "1" ] && { pdlog "AppImage missing: $APPIMAGE (SKIP_INSTALL=1)"; return 1; }
  ensure_cmd curl || return 1
  pdlog "downloading PenguDroid 0.3.0 AppImage (~446 MB, cached after this)"
  mkdir -p "$(dirname "$APPIMAGE")"
  curl -L --fail --retry 3 --retry-delay 2 -o "$APPIMAGE.tmp" "$APPIMAGE_URL" || return 1
  local got; got="$(sha256sum "$APPIMAGE.tmp" | awk '{print $1}')"
  if [ "$got" != "$APPIMAGE_SHA" ]; then
    pdlog "SHA-256 MISMATCH on AppImage: got $got want $APPIMAGE_SHA"
    rm -f "$APPIMAGE.tmp"; return 1
  fi
  pdlog "AppImage SHA-256 verified"
  mv "$APPIMAGE.tmp" "$APPIMAGE"; chmod +x "$APPIMAGE"
}

# ---------------------------------------------------------------- runtime
# The runtime tree (~1 GB download; ~2.3 GB total cache with the AppImage extract).
# doctor can inspect an APK without it, but a launch
# cannot; `pd-fast.sh` needs it. Kept separate so the static rung stays cheap.
runtime_present(){
  sudo -u "$PENGU_USER" env HOME="$PENGHOME" "$APPIMAGE" --cli runtime --status 2>/dev/null | grep -qi 'runtime:'
}
ensure_runtime(){
  runtime_present && return 0
  [ "$SKIP_INSTALL" = "1" ] && { pdlog "runtime missing and SKIP_INSTALL=1"; return 1; }
  pdlog "preparing runtime (~1 GB download + ~1.3 GB AppImage extract = ~2.3 GB cache, one-time) — this is the slow part"
  sudo -u "$PENGU_USER" env HOME="$PENGHOME" "$APPIMAGE" --cli runtime --download
}

# ---------------------------------------------------------------- leak guard
# Every launch holds a ~393 MB /tmp/pengudroid-art-* dir. Reap the ones no live
# process holds open, or /tmp silently fills and the NEXT boot fails obscurely.
reap(){
  for d in /tmp/pengudroid-art-*; do
    [ -d "$d" ] || continue
    if ! lsof +D "$d" >/dev/null 2>&1; then rm -rf "$d" 2>/dev/null || true; fi
  done
  rm -rf /tmp/pengudroid-libs/* 2>/dev/null || true
}
