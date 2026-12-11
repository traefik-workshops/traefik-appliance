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

nixpkgs_rev=$(jq -r '.nodes.nixpkgs.locked.rev' "$root/flake.lock")
images=$(nix eval --raw --file "$root/nix/images.nix" --apply '
  images: builtins.concatStringsSep "\n" (map
    (i: "- `${i.imageName}:${i.finalImageTag}@${i.imageDigest}`")
    (builtins.attrValues images))')

cat > "$out/RELEASE-NOTES.md" <<NOTES
# Traefik appliance $version

- Image: \`$name\`
- SHA-256: \`$(cut -d' ' -f1 "$out/SHA256SUMS")\`
- nixpkgs: \`$nixpkgs_rev\`

The binaries come from these container images:

$images
NOTES

echo "release: $out/$name ($(du -h "$out/$name" | cut -f1))"
