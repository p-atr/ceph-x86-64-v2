#!/usr/bin/env bash
# Mirror one published image to GitHub: the same tags as on ghcr.io, and a release for its date tag.
#   scripts/release.sh ceph|cephcsi DIR
# DIR holds what the build job wrote: tags (full image references, date tag first), digest, sbom.cdx.json
# Env: GH_TOKEN, GITHUB_REPOSITORY, GITHUB_SHA
set -euo pipefail
cd "$(dirname "$0")/.."
source versions.env
image=${1:?usage: release.sh ceph|cephcsi DIR}
dir=${2:?usage: release.sh ceph|cephcsi DIR}

mapfile -t refs < "$dir/tags"
tags=("${refs[@]##*:}")
fixed=${tags[0]}
repo_ref=${refs[0]%:*}
digest=$(cat "$dir/digest")

case "$image" in
  ceph)    title="Ceph $fixed";     latest=true ;;
  cephcsi) title="Ceph-CSI $fixed"; latest=false ;;
  *) echo "unknown image: $image" >&2; exit 2 ;;
esac

# Forced: moving tags follow the newest build, and a second build on one day replaces the date tag.
for t in "${tags[@]}"; do
  git tag -f "$t" "$GITHUB_SHA"
done
git push -f origin "${tags[@]/#/refs/tags/}"

notes=$(mktemp)
{
  echo '```bash'
  echo "docker pull $repo_ref:$fixed"
  echo '```'
  echo
  echo "| | |"
  echo "|---|---|"
  echo "| Image | [\`$repo_ref\`](https://github.com/$GITHUB_REPOSITORY/pkgs/container/$image) |"
  echo "| Digest | \`${digest#*@}\` |"
  # shellcheck disable=SC2016  # literal backticks
  echo "| Tags | $(printf '`%s` ' "${tags[@]}")|"
  echo "| Ceph | $CEPH_VERSION |"
  if [[ $image == cephcsi ]]; then echo "| Ceph-CSI | $CEPHCSI_VERSION |"; fi
  echo
  echo "Verify the signature:"
  echo
  echo '```bash'
  echo "cosign verify $digest \\"
  echo "  --certificate-oidc-issuer https://token.actions.githubusercontent.com \\"
  echo "  --certificate-identity \"https://github.com/$GITHUB_REPOSITORY/.github/workflows/build.yml@refs/heads/main\""
  echo '```'
} > "$notes"

sbom=$dir/$image-sbom.cdx.json
cp "$dir/sbom.cdx.json" "$sbom"

if gh release view "$fixed" >/dev/null 2>&1; then
  gh release edit "$fixed" --title "$title" --notes-file "$notes" --latest="$latest"
  gh release upload "$fixed" "$sbom" --clobber
else
  gh release create "$fixed" "$sbom" --verify-tag --title "$title" --notes-file "$notes" --latest="$latest"
fi
