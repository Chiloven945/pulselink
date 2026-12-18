#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
core=top.chiloven.pulselink
version=$(dotnet msbuild src/PulseLink/PulseLink.csproj -nologo -getProperty:Version)
version=${version%$'\r'}
[[ -n "$version" ]] || { echo "Missing SDK version" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/pulselink.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

check_manifest() {
    jq -e --arg name "$1" --arg version "$version" --arg core "$core" '
        .name == $name and .version == $version and
        ($name == $core or .dependencies[$core] == $version)
    ' > /dev/null || { echo "Package name, version or dependency mismatch for $1" >&2; return 1; }
}
