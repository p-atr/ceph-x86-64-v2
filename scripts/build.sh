#!/usr/bin/env bash
# Build an image from versions.env and print its tags (build output goes to stderr).
#   scripts/build.sh ceph|cephcsi
# Env: IMAGE_PREFIX (default localhost/ceph-x86-64-v2), ENGINE, BUILD_DATE, SOURCE_URL, SOURCE_REVISION
set -euo pipefail
cd "$(dirname "$0")/.."
source versions.env
image=${1:?usage: build.sh ceph|cephcsi}
ENGINE=${ENGINE:-$(command -v podman >/dev/null && echo podman || echo docker)}
IMAGE_PREFIX=${IMAGE_PREFIX:-localhost/ceph-x86-64-v2}
BUILD_DATE=${BUILD_DATE:-$(date -u +%Y%m%d)}

fpr=$(gpg --show-keys --with-colons keys/ceph-release.asc | awk -F: '/^fpr/{print $10; exit}')
[[ $fpr == "$CEPH_KEY_FPR" ]] || { echo "keys/ceph-release.asc is $fpr, expected $CEPH_KEY_FPR" >&2; exit 1; }

# Same tag scheme as upstream, plus a date tag per build for pinning.
case "$image" in
  ceph)    v=v$CEPH_VERSION; tags=("$v-$BUILD_DATE" "$v" "${v%.*}" "v$CEPH_MAJOR") ;;
  cephcsi) v=$CEPHCSI_VERSION; tags=("$v-$BUILD_DATE" "$v" "$v-amd64") ;;
  *) echo "unknown image: $image" >&2; exit 2 ;;
esac

args=(--build-arg "SOURCE_URL=${SOURCE_URL:-}"
      --build-arg "SOURCE_REVISION=${SOURCE_REVISION:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}")
while IFS= read -r kv; do args+=(--build-arg "$kv"); done < <(grep -E '^[A-Z_]+=' versions.env)
for t in "${tags[@]}"; do args+=(-t "$IMAGE_PREFIX/$image:$t"); done

"$ENGINE" build --pull -f "$image/Containerfile" "${args[@]}" . >&2
for t in "${tags[@]}"; do echo "$IMAGE_PREFIX/$image:$t"; done
