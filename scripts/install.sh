#!/usr/bin/env bash
# Install changed-objects into the tool cache and add it to PATH.
#
# CLI_VERSION and CLI_SHA256_<OS>_<arch> come from action.yml; INPUT_VERSION
# picks another version, checked against the checksums of its own release.
set -euo pipefail

case ${RUNNER_OS:-} in
  Linux) os=Linux ;;
  macOS) os=Darwin ;;
  *) echo "::error::changed-objects: runners on ${RUNNER_OS:-an unknown OS} are not supported; use Linux or macOS" >&2; exit 1 ;;
esac
case ${RUNNER_ARCH:-} in
  X64) arch=x86_64 ;;
  ARM64) arch=arm64 ;;
  *) echo "::error::changed-objects: runners on ${RUNNER_ARCH:-an unknown architecture} are not supported; use x86_64 or arm64" >&2; exit 1 ;;
esac

version=${INPUT_VERSION:-$CLI_VERSION}
version=v${version#v}
asset="changed-objects_${os}_${arch}.tar.gz"
url="https://github.com/babarot/changed-objects/releases/download/${version}"
dir="${RUNNER_TOOL_CACHE:?}/changed-objects/${version}/${arch}"

sha256() {
  if command -v sha256sum >/dev/null; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

if [[ ! -x "${dir}/changed-objects" ]]; then
  tmp=$(mktemp -d "${RUNNER_TEMP:-/tmp}/changed-objects.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL --retry 3 -o "${tmp}/${asset}" "${url}/${asset}"

  if [[ $version == "v${CLI_VERSION#v}" ]]; then
    var="CLI_SHA256_${os}_${arch}"
    want=${!var}
  else
    curl -fsSL --retry 3 -o "${tmp}/checksums.txt" "${url}/changed-objects_${version#v}_checksums.txt"
    want=$(awk -v f="$asset" '$2 == f { print $1 }' "${tmp}/checksums.txt")
  fi
  got=$(sha256 "${tmp}/${asset}")
  if [[ -z $want || $got != "$want" ]]; then
    echo "::error::changed-objects: the checksum of ${asset} ${version} is ${got}, not ${want:-listed}" >&2
    exit 1
  fi

  tar -xzf "${tmp}/${asset}" -C "$tmp" changed-objects
  mkdir -p "$dir"
  mv "${tmp}/changed-objects" "${dir}/changed-objects"
fi

echo "$dir" >>"${GITHUB_PATH:?}"
echo "changed-objects ${version} is in ${dir}"
