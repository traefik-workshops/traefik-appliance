#!/usr/bin/env bash
# Build the appliance image, and write its checksum and the release notes.
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "usage: $0 <out-dir>" >&2
  exit 2
fi

out=$1
root=$(cd "$(dirname "$0")/.." && pwd)
version=$(tr -d '\n' < "$root/VERSION")
name="traefik-appliance-$version-x86_64.qcow2"

mkdir -p "$out"
result=$(nix build "$root#qcow2" --no-link --print-out-paths)
image=$(find "$result" -name '*.qcow2' | head -n 1)
if [ -z "$image" ]; then
  echo "release: there is no qcow2 file in $result" >&2
  exit 1
fi
install -m 0644 "$image" "$out/$name"
(cd "$out" && sha256sum "$name" > SHA256SUMS)

binaries=$(nix build "$root#binaries" --no-link --print-out-paths)
python3 "$root/scripts/release_notes.py" --version "$version" --image "$name" \
  --sha256 "$(cut -d' ' -f1 "$out/SHA256SUMS")" --binaries "$binaries/bin" \
  > "$out/RELEASE-NOTES.md"

echo "release: $out/$name ($(du -h "$out/$name" | cut -f1))"
