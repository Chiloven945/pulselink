#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
canonical="$root/spec/scenarios/gatt.json"
unset PULSELINK_HW PULSELINK_HW_OUTPUT PULSELINK_SCENARIOS

usage() {
    cat <<'HELP'
Usage: bash tools/harness.sh [suite] [sdk] [device|file.json]

Suites   all  vectors  gatt  runtime  ws  menu
SDKs     all  rust  jvm  dotnet  zig
Devices  all  v2  v3  opossum  civet  paw10  paw11

The default is the interactive menu on a terminal and all tests in CI.
gatt replays a mock BLE scenario, optionally restricted to one device
or loaded from a custom JSON file. Device selection requires jq.
Every SDK runs locally. Failed runs return a nonzero exit status.
HELP
}

choose() {
    local PS3="$1 > " option
    shift
    select option in "$@"; do
        if [[ -n "$option" ]]; then
            printf '%s\n' "$option"
            return 0
        fi
    done
    return 1
}

menu() {
    local suite sdk device
    while true; do
        suite=$(choose Suite gatt vectors runtime ws all quit) || break
        [[ "$suite" != quit ]] || break
        sdk=$(choose SDK all rust jvm dotnet zig) || break
        device=all
        if [[ "$suite" == gatt ]]; then
            device=$(choose Device all v2 v3 opossum civet paw10 paw11) || break
        fi
        bash "$root/tools/harness.sh" "$suite" "$sdk" "$device" || printf 'Run failed. Select another suite or quit.\n' >&2
    done
}

run_rust() {
    cd "$root/pulselink-rs" || return 1
    if [[ "$suite" == vectors || "$suite" == all ]]; then
        diff -qr "$root/spec/test-vectors" crates/pulselink-protocol/tests/vectors || return 1
    fi
    local args=()
    case "$suite" in
        vectors) args=(-p pulselink-protocol --all-features --test vectors) ;;
        gatt)    args=(-p pulselink-integration-tests --test gatt) ;;
        runtime) args=(-p pulselink-runtime -p pulselink-device --all-features) ;;
        ws)      args=(-p pulselink-ws -p pulselink-relay --all-features) ;;
        all)     args=(--workspace --all-features) ;;
    esac
    cargo test --locked "${args[@]}"
}

run_jvm() {
    cd "$root/pulselink4j" || return 1
    local args=()
    case "$suite" in
        vectors) args=(:pulselink-protocol:test --tests '*VectorTest') ;;
        gatt)    args=(:pulselink-device:test --tests '*GattScenarioTest.gattScenarios') ;;
        runtime) args=(:pulselink-runtime:test :pulselink-device:test) ;;
        ws)      args=(:pulselink-ws:test) ;;
        all)     args=(test) ;;
    esac
    bash gradlew --console=plain --max-workers=3 "${args[@]}"
}

run_dotnet() {
    cd "$root/PulseLink.NET" || return 1
    local args=()
    case "$suite" in
        vectors) args=(--filter 'FullyQualifiedName~PulseLink.Tests.Vectors') ;;
        gatt)    args=(--filter 'FullyQualifiedName~GattScenarioTests.GattScenarios') ;;
        runtime) args=(--filter 'FullyQualifiedName~SessionTests|FullyQualifiedName~PlaybackTests|FullyQualifiedName~ConcurrencyTests|FullyQualifiedName~DiscoveryTests') ;;
        ws)      args=(--filter 'FullyQualifiedName~SocketTests') ;;
    esac
    if [[ "$suite" == ws || "$suite" == all ]] && [[ -z "${PULSELINK_RELAY_BIN:-}" ]]; then
        if [[ "$sdk" == all ]]; then
            (cd "$root/pulselink-rs" && cargo build --locked -p pulselink-relay) || return 1
            local target_dir="${CARGO_TARGET_DIR:-target}"
            if [[ "$target_dir" != /* ]]; then target_dir="$root/pulselink-rs/$target_dir"; fi
            export PULSELINK_RELAY_BIN="$target_dir/debug/pulselink-relay"
            if [[ -f "$PULSELINK_RELAY_BIN.exe" ]]; then PULSELINK_RELAY_BIN+=.exe; fi
            [[ -x "$PULSELINK_RELAY_BIN" ]] || { echo 'Set PULSELINK_RELAY_BIN to the local relay executable.' >&2; return 1; }
        else
            echo 'Set PULSELINK_RELAY_BIN to include the repository relay integration test.' >&2
        fi
    fi
    dotnet test tests/PulseLink.Tests.csproj -m:1 -c Release -v:minimal "${args[@]}" || return 1
    if [[ "$suite" == all ]]; then
        dotnet build -m:1 -c Release || return 1
        dotnet test tests/PulseLink.Tests.csproj -m:1 -c Release --no-restore -p:TestStandard=true
    fi
}

run_zig() {
    cd "$root/pulselink.zig" || return 1
    local args=()
    case "$suite" in
        vectors) args=(test-protocol) ;;
        gatt)    args=(test-device "-Dscenarios=$PULSELINK_SCENARIOS") ;;
        runtime) args=(test-runtime test-device) ;;
        ws)      args=(test-ws ws-smoke) ;;
        all)     args=(test) ;;
    esac
    if [[ "$suite" == all && "$(uname -s)" == Linux ]]; then args+=(ws-smoke); fi
    zig build "${args[@]}" -j3 --summary all
}

if (( $# == 0 )) && [[ -t 0 && -t 1 ]]; then
    menu
    exit 0
fi
suite="${1:-all}"
sdk="${2:-all}"
selection="${3:-all}"
case "$suite" in
    -h|--help|help) usage; exit 0 ;;
    menu) menu; exit 0 ;;
    all|vectors|gatt|runtime|ws) ;;
    *) usage >&2; exit 2 ;;
esac
case "$sdk" in
    all) targets=(rust jvm dotnet zig) ;;
    rust|jvm|dotnet|zig) targets=("$sdk") ;;
    *) usage >&2; exit 2 ;;
esac
if (( $# > 3 )) || [[ "$suite" != gatt && "$selection" != all ]]; then
    usage >&2
    exit 2
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/pulselink-harness.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
if [[ "$suite" == vectors ]] && command -v jq >/dev/null; then
    jq -sr '"Protocol cases  \(map(.cases | length) | add)"' "$root"/spec/test-vectors/*/*.json
fi
if [[ "$suite" == gatt ]]; then
    source_file=
    case "$selection" in
        all) source_file="$canonical" ;;
        v2) name='D-LAB ESTIM01' ;;
        v3) name=47L121000 ;;
        opossum) name=47L127000 ;;
        civet) name=47L124000 ;;
        paw10) name=47L120100 ;;
        paw11) name=47L120300 ;;
        *.json) source_file="$(cd -- "$(dirname -- "$selection")" && pwd)/$(basename -- "$selection")" ;;
        *) usage >&2; exit 2 ;;
    esac
    if [[ -z "${source_file:-}" ]]; then
        source_file="$work/selected.json"
        jq -e --arg name "$name" '[.[] | select(.name == $name)] | select(length > 0)' "$canonical" > "$source_file"
    fi
    [[ -r "$source_file" ]] || { printf 'Cannot read %s\n' "$source_file" >&2; exit 2; }
    export PULSELINK_SCENARIOS="$source_file"
    if command -v jq >/dev/null; then
        jq -r '.[] | .name, (.steps[] | "  \(.op) \((.args // []) | join(" "))  →  \(.writes | join("  "))" +
            (if .reply then "  ←  \(.reply)" else "" end))' "$source_file"
    fi
fi

failures=()
for target in "${targets[@]}"; do
    log="$work/$target.log"
    printf '%-10s %-9s ' "$suite" "$target"
    start=$SECONDS
    if ( "run_$target" ) >"$log" 2>&1; then
        printf 'PASS  %ss\n' "$((SECONDS - start))"
        if [[ "$target" == dotnet ]]; then grep -E '^(Passed!|Set PULSELINK_RELAY_BIN)' "$log" || true; fi
    else
        printf 'FAIL  %ss\n' "$((SECONDS - start))"
        cat "$log" >&2
        failures+=("$target")
    fi
done
if (( ${#failures[@]} )); then
    printf 'Failed SDKs  %s\n' "${failures[*]}" >&2
    exit 1
fi
