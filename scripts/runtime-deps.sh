#!/bin/bash
# Used inside Containerfile build stages: list the Ubuntu packages that provide the
# shared libraries needed by the ELF files under a staging root (default /out).
# Libraries shipped in the staging root itself are skipped.
#   runtime-deps /out > /deps/<component>
set -euo pipefail
root=${1:-/out}
libdirs=$(find "$root" -name '*.so*' -printf '%h\n' | sort -u | paste -sd:)
find "$root" -type f -print0 | while IFS= read -r -d '' f; do
  head -c4 "$f" 2>/dev/null | grep -q $'\x7fELF' || continue
  LD_LIBRARY_PATH="$libdirs" ldd "$f" 2>/dev/null | awk '/=> \//{print $3}'
done | sort -u | while read -r lib; do
  case "$lib" in "$root"/*) continue ;; esac
  dpkg -S "$(readlink -f "$lib")" 2>/dev/null || dpkg -S "$lib" 2>/dev/null || { echo "no package for $lib" >&2; exit 1; }
done | cut -d: -f1 | sort -u
