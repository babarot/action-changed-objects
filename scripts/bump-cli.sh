#!/usr/bin/env bash
# Point action.yml at another release of changed-objects: its version, and
# the SHA-256 of its archives from the release's checksums.txt.
#
#   scripts/bump-cli.sh v0.4.1
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <version>" >&2
  exit 2
fi
version=v${1#v}
root=$(cd "$(dirname "$0")/.." && pwd)
url="https://github.com/babarot/changed-objects/releases/download/${version}/changed-objects_${version#v}_checksums.txt"

checksums=$(curl -fsSL --retry 3 "$url")
args=(-e "s/^\( *CLI_VERSION: \).*/\1${version}/")
for target in Linux_x86_64 Linux_arm64 Darwin_x86_64 Darwin_arm64; do
  sum=$(awk -v f="changed-objects_${target}.tar.gz" '$2 == f { print $1 }' <<<"$checksums")
  if [[ -z $sum ]]; then
    echo "no checksum for changed-objects_${target}.tar.gz in ${url}" >&2
    exit 1
  fi
  args+=(-e "s/^\( *CLI_SHA256_${target}: \).*/\1${sum}/")
done

tmp=$(mktemp)
sed "${args[@]}" "$root/action.yml" >"$tmp"
mv "$tmp" "$root/action.yml"
git -C "$root" diff --stat -- action.yml
