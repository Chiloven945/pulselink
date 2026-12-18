#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/package-common.sh"

plugins=src/PulseLink/bin/Release/netstandard2.1
mkdir -p artifacts
if command -v sha256sum >/dev/null; then
    hash=(sha256sum)
else
    hash=(shasum -a 256)
fi

metadata() {
    local name=$1 path=$2 guid
    guid=$(printf '%s/%s' "$name" "$path" | "${hash[@]}")
    printf 'fileFormatVersion: 2\nguid: %.32s\n' "$guid"
    if [[ -d "$path" ]]; then
        printf 'folderAsset: yes\nDefaultImporter:\n  externalObjects: {}\n'
        return
    fi
    case "$path" in
        *.dll)
            cat <<'YAML'
PluginImporter:
  externalObjects: {}
  serializedVersion: 2
  isPreloaded: 0
  isOverridable: 0
  isExplicitlyReferenced: 0
  validateReferences: 1
  platformData:
  - first:
      Any:
    second:
      enabled: 1
      settings: {}
YAML
            ;;
        *.cs)
            cat <<'YAML'
MonoImporter:
  externalObjects: {}
  serializedVersion: 2
  defaultReferences: []
  executionOrder: 0
YAML
            ;;
        *.asmdef) printf 'AssemblyDefinitionImporter:\n  externalObjects: {}\n' ;;
        *) printf 'TextScriptImporter:\n  externalObjects: {}\n' ;;
    esac
}

pack() {
    local name=$1 path
    shift
    local stage="$work/$name" archive="artifacts/$name-$version.tgz"
    check_manifest "$name" < "unity/Packages/$name/package.json"
    mkdir -p "$stage/package"
    cp -R "unity/Packages/$name/." "$stage/package/"
    cp ../LICENSE "$stage/package/LICENSE.md"
    cp docs/unity.md "$stage/package/README.md"
    mkdir -p "$stage/package/Runtime/Plugins"
    cp "$@" "$stage/package/Runtime/Plugins/"
    (
        cd "$stage/package"
        find . -name '*~' -prune -o ! -name . ! -name '*.meta' -print0 |
            while IFS= read -r -d '' path; do
                metadata "$name" "${path#./}" > "$path.meta"
            done
    )
    COPYFILE_DISABLE=1 tar --format=ustar -czf "$archive" -C "$stage" package
    printf '%s\n' "$archive"
}

pack "$core" "$plugins"/PulseLink{,.Core,.Protocol,.Transport,.Runtime,.Devices}.dll \
    testing/bin/Release/netstandard2.1/PulseLink.Testing.dll
pack "$core.websocket" "$plugins/PulseLink.WebSockets.dll"
