#!/bin/bash
# Runs inside the ceph image (via scripts/test.sh): a one-node cluster where every Ceph
# process runs on the emulated CPU. The OSD uses MemStore because QEMU user mode lacks
# Linux AIO, which BlueStore needs (BlueStore's binaries are covered by the ISA check).
set -euo pipefail
Q=(/qemu -cpu "${QEMU_CPU:?}")
D=/tmp/smoke
mkdir -p "$D"/{mon,mgr,osd,run,log,bin}
FSID=$(cat /proc/sys/kernel/random/uuid)
OSD_UUID=$(cat /proc/sys/kernel/random/uuid)
cat > "$D/ceph.conf" <<EOF
[global]
fsid = $FSID
mon host = v2:127.0.0.1:3300
osd pool default size = 1
mon allow pool size one = true
osd crush chooseleaf type = 0
run dir = $D/run
log file = $D/log/\$name.log
keyring = $D/keyring
mon data = $D/mon
mgr data = $D/mgr
osd data = $D/osd
osd objectstore = memstore
memstore device bytes = 1073741824
mgr initial modules = dashboard prometheus iostat rgw nfs
EOF
export CEPH_CONF=$D/ceph.conf PATH="$D/bin:$PATH"
printf '#!/bin/sh\nexec %s /usr/bin/python3 /usr/bin/ceph --connect-timeout 30 "$@"\n' "${Q[*]}" > "$D/bin/ceph"
chmod +x "$D/bin/ceph"
on_exit() { local rc=$?; [ "$rc" -eq 0 ] || tail -n 30 "$D"/log/*.log; exit "$rc"; }
trap on_exit EXIT
wait_for() { timeout 600 bash -c "until $1; do sleep 5; done"; }

key() { "${Q[@]}" /usr/bin/ceph-authtool "$D/keyring" --gen-key -n "$@" >/dev/null; }
"${Q[@]}" /usr/bin/ceph-authtool --create-keyring "$D/keyring" >/dev/null
key mon. --cap mon 'allow *'
key client.admin --cap mon 'allow *' --cap osd 'allow *' --cap mgr 'allow *' --cap mds 'allow *'
key mgr.x --cap mon 'allow profile mgr' --cap osd 'allow *' --cap mds 'allow *'
"${Q[@]}" /usr/bin/monmaptool --create --addv a "[v2:127.0.0.1:3300]" --fsid "$FSID" "$D/monmap" >/dev/null

"${Q[@]}" /usr/bin/ceph-mon --mkfs -i a --monmap "$D/monmap" --keyring "$D/keyring"
"${Q[@]}" /usr/bin/ceph-mon -i a &
wait_for "ceph -s >/dev/null 2>&1"
"${Q[@]}" /usr/bin/ceph-mgr -i x &
wait_for "ceph mgr stat 2>/dev/null | grep -q '\"available\": true'"

OSD_ID=$(ceph osd new "$OSD_UUID")
"${Q[@]}" /usr/bin/ceph-osd -i "$OSD_ID" --mkfs --osd-uuid "$OSD_UUID" --mkkey --no-mon-config --keyring "$D/osd/keyring"
ceph auth add "osd.$OSD_ID" osd 'allow *' mon 'allow profile osd' mgr 'allow profile osd' -i "$D/osd/keyring" >/dev/null
"${Q[@]}" /usr/bin/ceph-osd -i "$OSD_ID" --keyring "$D/osd/keyring" &
wait_for "ceph osd stat 2>/dev/null | grep -q '1 up'"

ceph osd pool create smoke 8 >/dev/null
ceph osd pool application enable smoke rbd >/dev/null
head -c 4194304 /dev/urandom > "$D/in"
"${Q[@]}" /usr/bin/rados -p smoke put obj "$D/in"
"${Q[@]}" /usr/bin/rados -p smoke get obj "$D/out" && cmp "$D/in" "$D/out"
"${Q[@]}" /usr/bin/rbd import "$D/in" smoke/img
"${Q[@]}" /usr/bin/rbd export smoke/img "$D/out2" >/dev/null 2>&1 && cmp "$D/in" "$D/out2"

if ceph health detail | grep MGR_MODULE; then echo "a mgr module failed"; exit 1; fi
ceph -s
