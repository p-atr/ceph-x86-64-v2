#!/usr/bin/env bash
# Test an image on an emulated x86-64-v2 CPU (QEMU user mode, needs qemu-user-static).
#   scripts/test.sh ceph|cephcsi IMAGE
#   scripts/test.sh control IMAGE    an official v3 image must FAIL (proves the emulation works)
# QEMU_CPU defaults to Westmere, not Nehalem: Ceph 21's CRC32C uses PCLMULQDQ.
set -euo pipefail
cd "$(dirname "$0")/.."
kind=${1:?usage: test.sh ceph|cephcsi|control IMAGE}
img=${2:?usage: test.sh ceph|cephcsi|control IMAGE}
ENGINE=${ENGINE:-$(command -v podman >/dev/null && echo podman || echo docker)}
QEMU_CPU=${QEMU_CPU:-Westmere}
QEMU=${QEMU:-$(command -v qemu-x86_64-static || echo "$PWD/.cache/qemu-x86_64-static")}

run() { "$ENGINE" run --rm --network none --entrypoint "" -e QEMU_CPU="$QEMU_CPU" \
          -v "$QEMU:/qemu:ro" -v "$PWD/scripts:/t:ro" "$img" "$@"; }
emu() { run /qemu -cpu "$QEMU_CPU" "$@"; }

# No ELF file may declare (GNU property note) that it needs x86-64-v3 or v4.
isa_check() {
  local d c bad
  d=$(mktemp -d); c=$("$ENGINE" create "$img")
  "$ENGINE" export "$c" | tar -x -C "$d" usr 2>/dev/null || true
  "$ENGINE" rm "$c" >/dev/null
  bad=$(find "$d/usr" -type f -print0 | { xargs -0 readelf -n 2>/dev/null || true; } \
        | awk '/^File: /{f=$2} /ISA needed:.*v[34]/{print f": "$0}')
  chmod -R u+w "$d"; rm -rf "$d"
  [[ -z $bad ]] || { echo "FAIL needs more than x86-64-v2:"; echo "$bad"; exit 1; }
  echo "PASS no ELF file needs more than x86-64-v2"
}

case "$kind" in
  control)
    if emu /usr/bin/ceph-osd --version; then echo "FAIL $img ran on $QEMU_CPU"; exit 1; fi
    echo "PASS $img fails on $QEMU_CPU as expected" ;;
  ceph)
    isa_check
    for b in ceph-mon ceph-mgr ceph-osd ceph-mds radosgw rbd-mirror cephfs-mirror rados rbd \
             ceph-fuse rbd-nbd ceph-authtool monmaptool osdmaptool ceph-bluestore-tool; do
      emu "/usr/bin/$b" --version >/dev/null || { echo "FAIL $b"; exit 1; }
    done
    emu /usr/bin/python3 /usr/sbin/ceph-volume --help >/dev/null
    emu /usr/bin/python3 -c 'import rados, rbd, cephfs, rgw, numpy, scipy, sklearn, cryptography, bcrypt, cherrypy, asyncssh, jwt, yaml, jinja2, jmespath'
    echo "PASS binaries and python modules run on $QEMU_CPU"
    run bash /t/smoke-cluster.sh
    echo "PASS one-node cluster works on $QEMU_CPU" ;;
  cephcsi)
    isa_check
    for b in /usr/local/bin/cephcsi /usr/bin/rbd /usr/bin/ceph-fuse /usr/bin/rbd-nbd /usr/bin/rados; do
      emu "$b" --version >/dev/null || { echo "FAIL $b"; exit 1; }
    done
    echo "PASS cephcsi and ceph tools run on $QEMU_CPU" ;;
  *) echo "unknown kind: $kind" >&2; exit 2 ;;
esac
