#!/usr/bin/env bash
# Bump versions.env to the newest Ceph ${CEPH_MAJOR}.x and Ceph-CSI v3.x, refresh upstream/
# and the package lists, and write the pull request: pr-title.txt + pr-notes.md (none: up to date).
# A Ceph release is taken only once its official image exists: the versions of the components
# we build from source (Ganesha, tcmu-runner, ceph-iscsi) are read from that image.
set -euo pipefail
cd "$(dirname "$0")/.."
source versions.env
ENGINE=${ENGINE:-$(command -v podman >/dev/null && echo podman || echo docker)}
rm -f pr-title.txt pr-notes.md
body=$(mktemp); title=()
note() { printf '%s\n' "$@" >> "$body"; }
set_var() { sed -i "s|^$1=.*|$1=$2|" versions.env; }
newer() { [[ -n $2 && $1 != "$2" && $(printf '%s\n' "$1" "$2" | sort -V | tail -1) == "$2" ]]; }
gh() { curl -fsSL ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} "https://api.github.com/$1"; }
sha() { gh "repos/$1/commits/$2" | python3 -c 'import json,sys; print(json.load(sys.stdin)["sha"])'; }

# Ceph
ceph=$(curl -fsSL https://download.ceph.com/ | grep -oE "debian-${CEPH_MAJOR}\.[0-9]+\.[0-9]+/" | grep -oE '[0-9.]+[0-9]' \
  | sort -uV | while read -r v; do
      curl -fsI "https://download.ceph.com/debian-$v/dists/$UBUNTU_CODENAME/InRelease" >/dev/null 2>&1 && echo "$v"
    done | tail -1)
official=quay.io/ceph/ceph:v$ceph
if newer "$CEPH_VERSION" "$ceph" && ! "$ENGINE" pull -q "$official" >/dev/null 2>&1; then
  echo "Ceph $ceph: Ubuntu packages exist, official image $official not yet; waiting"
elif newer "$CEPH_VERSION" "$ceph"; then
  # ceph --version, then "VERSION RELEASE" of nfs-ganesha, tcmu-runner, ceph-iscsi
  mapfile -t info < <("$ENGINE" run --rm --entrypoint "" "$official" bash -c \
    'ceph --version; rpm -q --qf "%{VERSION} %{RELEASE}\n" nfs-ganesha tcmu-runner ceph-iscsi')
  ceph_commit=$(grep -oE '[0-9a-f]{40}' <<< "${info[0]}")
  ganesha=V$(cut -d' ' -f1 <<< "${info[1]}")
  tcmu=$(sha open-iscsi/tcmu-runner "$(grep -oE '\.g[0-9a-f]+' <<< "${info[2]}" | cut -c3-)")
  iscsi=$(sha ceph/ceph-iscsi "$(grep -oE '\.g[0-9a-f]+' <<< "${info[3]}" | cut -c3-)")
  ganesha_commit=$(sha nfs-ganesha/nfs-ganesha "$ganesha")
  note "### Ceph $CEPH_VERSION to $ceph" "" \
    "- Release notes: https://docs.ceph.com/en/latest/releases/$CEPH_RELEASE/" \
    "- Changes: https://github.com/ceph/ceph/compare/v$CEPH_VERSION...v$ceph" \
    "- Read from the official image \`$official\`, used for the source-built components:" "" \
    "  | | before | now |" "  |---|---|---|" \
    "  | Ceph commit | \`${CEPH_COMMIT:0:10}\` | \`${ceph_commit:0:10}\` |" \
    "  | NFS-Ganesha | $GANESHA_VERSION | $ganesha |" \
    "  | tcmu-runner | \`${TCMU_RUNNER_COMMIT:0:10}\` | \`${tcmu:0:10}\` |" \
    "  | ceph-iscsi | \`${CEPH_ISCSI_COMMIT:0:10}\` | \`${iscsi:0:10}\` |" ""
  set_var CEPH_VERSION "$ceph"; set_var CEPH_COMMIT "$ceph_commit"
  set_var GANESHA_VERSION "$ganesha"; set_var GANESHA_COMMIT "$ganesha_commit"
  set_var TCMU_RUNNER_COMMIT "$tcmu"; set_var CEPH_ISCSI_COMMIT "$iscsi"
  CEPH_VERSION=$ceph; title+=("Ceph $ceph")
fi

# Ceph-CSI
csi=$(gh "repos/ceph/ceph-csi/releases?per_page=30" | python3 -c '
import json, sys
tags = [r["tag_name"] for r in json.load(sys.stdin) if not r["prerelease"] and not r["draft"]]
tags = [t for t in tags if t.startswith("v3.") and t[1:].replace(".", "").isdigit()]
print(max(tags, key=lambda t: [int(x) for x in t[1:].split(".")], default=""))')
if newer "$CEPHCSI_VERSION" "$csi"; then
  commit=$(sha ceph/ceph-csi "$csi")
  raw=https://raw.githubusercontent.com/ceph/ceph-csi/$commit
  go=$(curl -fsSL "$raw/go.mod" | awk '$1=="go"{print $2; exit}')
  go_ceph=$(curl -fsSL "$raw/build.env" | awk -F= '$1=="CEPH_VERSION"{print $2; exit}')
  note "### Ceph-CSI $CEPHCSI_VERSION to $csi" "" \
    "- Release notes: https://github.com/ceph/ceph-csi/releases/tag/$csi" \
    "- Commit \`${commit:0:10}\`, Go $go, go-ceph build tag \`$go_ceph\`" ""
  set_var CEPHCSI_VERSION "$csi"; set_var CEPHCSI_COMMIT "$commit"
  set_var CEPHCSI_GOLANG_VERSION "$go"; set_var CEPHCSI_GO_CEPH_TAG "$go_ceph"
  CEPHCSI_COMMIT=$commit; title+=("Ceph-CSI $csi")
fi

[[ ${#title[@]} -gt 0 ]] || { echo "up to date"; rm -f "$body"; exit 0; }

# upstream build files and package lists
note "### Upstream build files"
refresh() {  # refresh FILE URL
  curl -fsSL "$2" -o "$1.new"
  if cmp -s "$1" "$1.new"; then note "- \`$1\`: unchanged"
  else note "- \`$1\`: **changed**, review:" "" '```diff'; diff -u "$1" "$1.new" | tail -n +3 >> "$body" || true; note '```'; fi
  mv "$1.new" "$1"; sha256sum "$1" | awk '{print $1}' > "$1.sha256"
}
refresh upstream/ceph-Containerfile "https://raw.githubusercontent.com/ceph/ceph/v$CEPH_VERSION/container/Containerfile"
refresh upstream/cephcsi-Dockerfile "https://raw.githubusercontent.com/ceph/ceph-csi/$CEPHCSI_COMMIT/deploy/cephcsi/image/Dockerfile"
note "" "### Package lists"
if out=$(python3 scripts/gen-packages.py 2>&1); then
  note "- Regenerated from upstream: OK"
else
  note "- **Failed:** map the new package(s) in \`upstream/package-map.txt\` on this branch:" "" '```' "$out" '```'
fi

{ echo "Automated update by \`upstream-watch\`."; echo; cat "$body"; cat <<'EOF'

### Before merging
- [ ] CI is green on this branch: build, tests on the emulated x86-64-v2 CPU, parity with the official image
- [ ] Upstream build file changes above (if any) are reviewed

Images are published after the merge, by the build on `main`.
EOF
} > pr-notes.md
rm -f "$body"
t=$(printf '%s, ' "${title[@]}"); echo "${t%, }" > pr-title.txt
cat pr-title.txt pr-notes.md
