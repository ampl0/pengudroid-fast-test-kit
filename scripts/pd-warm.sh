#!/usr/bin/env bash
# pd-warm.sh — WARM CACHE / SNAPSHOT the whole PenguDroid stack to a tarball.
#
# The single biggest time sink is re-downloading + re-preparing:
#   * AppImage         ~450 MB
#   * Android runtime  ~2.3 GB total cache (downloads + extracts on first run)
#   * prefix/oat cache ~70 MB
# Every fresh session pays this again. Snapshot it once; restore in seconds.
#
# Usage:
#   pd-warm.sh save  [out.tar.zst]     # after one successful launch
#   pd-warm.sh load  [in.tar.zst]      # at the start of a new session
#   pd-warm.sh size
set -euo pipefail

ACTION="${1:?usage: pd-warm.sh save-or-load-or-size [archive]}"
ARCHIVE="${2:-/tmp/opencode/pengudroid-warm.tar.zst}"
PENGHOME="${PENGHOME:-/home/pengu}"
APPIMAGE="${APPIMAGE:-/opt/pengudroid/PenguDroid-0.3.0-x86_64.AppImage}"

paths=(
  "$APPIMAGE"
  "$PENGHOME/.cache/pengudroid"
  "$PENGHOME/.local/share/pengudroid"
  "$PENGHOME/.config/pengudroid"
)

case "$ACTION" in
  size)
    du -sh "${paths[@]}" 2>/dev/null || true
    ;;
  save)
    echo "saving warm snapshot -> $ARCHIVE"
    # do NOT snapshot /tmp/pengudroid-art-* (393 MB each, not part of warm state)
    tar --zstd -cf "$ARCHIVE" -C / \
      "${paths[@]#/}" 2>/dev/null || \
    tar -cf "$ARCHIVE" -C / "${paths[@]#/}"
    ls -lh "$ARCHIVE"
    echo "restore later with:  pd-warm.sh load $ARCHIVE"
    ;;
  load)
    [ -f "$ARCHIVE" ] || { echo "missing $ARCHIVE"; exit 1; }
    echo "restoring $ARCHIVE ..."
    tar -xf "$ARCHIVE" -C /
    chmod +x "$APPIMAGE" 2>/dev/null || true
    # reap leaked per-launch dirs from any earlier life on this box
    for d in /tmp/pengudroid-art-*; do [ -d "$d" ] && rm -rf "$d" 2>/dev/null || true; done
    echo "OK. Restart sway if needed:  pd-fast.sh <apk> --tabs 0,1,2,3"
    ;;
  *) echo "usage: pd-warm.sh save-or-load-or-size [archive]"; exit 2;;
esac
