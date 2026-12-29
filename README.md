# ceph-x86-64-v2

Ceph and Ceph-CSI container images for older x86-64 CPUs, built from Ceph's own packages.

Since Ceph 21 (Umbrella), the official `quay.io/ceph/ceph` image is built on Rocky Linux 10,
which requires an x86-64-v3 CPU (AVX2). On older servers the daemons die with
`Illegal instruction`. Ceph-CSI moved to Rocky Linux 10 in v3.18.

These images contain the same Ceph release as the official images, installed from
`download.ceph.com` on Ubuntu 24.04 LTS. Ceph's Ubuntu packages are built for the x86-64
baseline.

This project is not affiliated with the Ceph project. The Ceph software in the images is
unmodified and comes from Ceph's signed package repository.

| Image | Contents | Replaces |
|---|---|---|
| `ghcr.io/p-atr/ceph` | Ceph 21.x for cephadm | `quay.io/ceph/ceph` |
| `ghcr.io/p-atr/cephcsi` | Ceph-CSI, built against the Ceph 21.x client libraries | `quay.io/cephcsi/cephcsi` |

## CPU requirements

The images need x86-64-v2 and PCLMULQDQ: Intel Westmere (2010) or newer, AMD Bulldozer (2011)
or newer. Xeon E5 v1 and v2 qualify.

Older CPUs do not work:

- Below x86-64-v2 (for example Core 2), `radosgw` crashes with `Illegal instruction`.
- On first-generation Nehalem (Xeon 5500), Ceph 21 crashes in its CRC32C code, which uses
  PCLMULQDQ on every CPU with SSE4.2. This applies to every build of Ceph 21.

To check a host, run `grep -o -w -e sse4_2 -e popcnt -e pclmulqdq /proc/cpuinfo | sort -u`.
It must print all three flags.

## Tags

The tags follow upstream, plus one date tag per build:

| Image | Fixed tag | Moving tags |
|---|---|---|
| ceph | `v<version>-<date>` | `v<version>`, `v21.2`, `v21` |
| cephcsi | `v<version>-<date>` | `v<version>`, `v<version>-amd64` |

The images are rebuilt every week with current Ubuntu updates, and each build gets a new date
tag. Pin a date tag in production. The `ceph.version` label of the cephcsi image names its
Ceph client library version.

The repository has git tags with the same names. Each date tag also has a
[GitHub release](../../releases) with the image digest and the SBOM.

## Ceph image

The image uses the same paths, the same LVM settings and the same `ceph` user (uid and gid 167)
as the official image. Ubuntu's packages would create uid 64045; the image keeps 167 so that
existing data in `/var/lib/ceph` stays readable.

To switch a cephadm cluster to the image, pick a date tag from the [releases](../../releases):

```bash
ceph orch upgrade start --image ghcr.io/p-atr/ceph:v<version>-<date>
ceph orch upgrade status
```

You can switch back to an official image the same way on x86-64-v3 hosts.

The tests run on an emulated CPU, so you may want to try the image on one host's OSDs first. A
[staggered upgrade](https://docs.ceph.com/en/latest/cephadm/upgrade/#staggered-upgrade) needs
the mgr, mon and crash daemons on all hosts to be upgraded before any OSD:

```bash
ceph orch upgrade start --image ghcr.io/p-atr/ceph:v<version>-<date> --daemon-types mgr,mon,crash
# when that has finished:
ceph orch upgrade start --image ghcr.io/p-atr/ceph:v<version>-<date> --daemon-types osd --hosts <host>
```

To upgrade the rest, run the first command without `--daemon-types`.

Ceph does not package NFS-Ganesha, the iSCSI gateway (tcmu-runner, ceph-iscsi),
ceph-node-proxy, ceph-smb-ctl and the k8sevents mgr module for Ubuntu. The image builds them
from the same source revisions as the official image.

libstoragemgmt is missing because Ubuntu does not package it, so `ceph orch device ident-on`
and `fault-on` (disk LEDs) do not work. [`upstream/parity-allow.txt`](upstream/parity-allow.txt)
lists every difference to the official image with its reason.

## Ceph-CSI image

Set the image in the CSI deployment, for example in the `Driver` resource of the
[Ceph-CSI operator](https://github.com/ceph/ceph-csi-operator) or with the `image.repository`
and `image.tag` values of the Helm charts.

Ceph-CSI also publishes `-rocky9` tags (for example `quay.io/cephcsi/cephcsi:v<version>-rocky9`)
that run on older CPUs. They use Ceph's EL9 packages.

## Checks

CI runs these checks:

1. [`scripts/gen-packages.py`](scripts/gen-packages.py) generates the package lists from the
   upstream Containerfile of the same release, mapped through
   [`upstream/package-map.txt`](upstream/package-map.txt). A new upstream package without a
   mapping fails the build.
2. All Ceph packages must have exactly the version in [`versions.env`](versions.env). Everything
   built from source is pinned to a commit.
3. [`scripts/test.sh`](scripts/test.sh) fails if any binary declares that it needs more than
   x86-64-v2. It then runs the daemons, the Python modules and a one-node cluster with RADOS and
   RBD I/O on an emulated Westmere CPU (QEMU). The OSD uses MemStore there, because QEMU does
   not emulate the Linux AIO calls that BlueStore needs.
4. Once a week, the official v21 image must crash on the same emulated CPU, which proves that
   the emulation works.
5. [`scripts/parity.py`](scripts/parity.py) compares the image with the official one: Ceph
   version and commit, every command, the mgr modules, uid and gid, and the versions of the
   components built from source. Each difference must be listed in
   [`upstream/parity-allow.txt`](upstream/parity-allow.txt).

Published images are signed with cosign (keyless, GitHub OIDC) and carry a CycloneDX SBOM:

```bash
cosign verify ghcr.io/p-atr/ceph:v<version> \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity "https://github.com/p-atr/ceph-x86-64-v2/.github/workflows/build.yml@refs/heads/main"
```

## Updates

The `upstream-watch` workflow runs daily. When Ceph 21.x or Ceph-CSI has a new release, it
updates `versions.env`, the upstream build files and the package lists, and opens a pull
request that shows any change to the upstream build files. A new Ceph release is picked up once
its official image exists, because the versions of the source-built components are read from it.

Moving to the next Ceph major version is a manual change of `versions.env`. Check Ceph's
[OS recommendations](https://docs.ceph.com/en/latest/start/os-recommendations/) for the
matching Ubuntu release.

## Building locally

You need podman or docker, gpg and python3. The tests also need `qemu-user-static` and
`readelf` (binutils).

```bash
source versions.env            # sets CEPH_VERSION
scripts/build.sh ceph          # prints the tags
scripts/build.sh cephcsi
scripts/test.sh ceph localhost/ceph-x86-64-v2/ceph:v$CEPH_VERSION
scripts/test.sh control quay.io/ceph/ceph:v$CEPH_VERSION
scripts/parity.py ceph localhost/ceph-x86-64-v2/ceph:v$CEPH_VERSION   # needs an x86-64-v3 CPU
```

## License

The files in this repository are licensed under the Apache License 2.0. The images contain
Ceph (LGPL-2.1, LGPL-3.0 and others), Ceph-CSI (Apache-2.0) and Ubuntu packages under their
own licenses.
