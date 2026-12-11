#!/usr/bin/env bash
# Publish the files that scripts/release.sh wrote as the GitHub release of a tag.
set -euo pipefail

if [ $# -ne 2 ]; then
  echo "usage: $0 <tag> <out-dir>" >&2
  exit 2
fi

tag=$1
out=$2
flags=(--verify-tag --title "$tag" --notes-file "$out/RELEASE-NOTES.md")
case "$tag" in *-*) flags+=(--prerelease) ;; esac
gh release create "$tag" "$out"/*.qcow2 "$out/SHA256SUMS" "${flags[@]}"
