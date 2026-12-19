#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/package-common.sh"

mkdir "$work/nuget" "$work/unity" "$work/feed"

compare_release() {
    local packed=$1 expected=$2
    if ! cmp -s "$packed" "$expected"; then
        echo "Missing or stale packaged file, expected $expected" >&2
        return 1
    fi
}

for module in PulseLink{,.Core,.Protocol,.Transport,.Runtime,.Devices,.WebSockets,.Bluetooth}; do
    package="PulseLink.NET${module#PulseLink}.$version.nupkg"
    cp "artifacts/$package" "$work/feed/"
    targets=(net10.0 netstandard2.1)
    if [[ "$module" == PulseLink.Bluetooth ]]; then
        targets=(net10.0 net10.0-windows10.0.19041.0)
    fi
    for target in "${targets[@]}"; do
        folder=${target/%windows10.0.19041.0/windows10.0.19041}
        unzip -p "$work/feed/$package" "lib/$folder/$module.dll" > "$work/packed.dll"
        compare_release "$work/packed.dll" "src/$module/bin/Release/$target/$module.dll"
    done
done

cp scripts/Consumer.cs "$work/nuget/"
cp scripts/Consumer.cs "$work/unity/"

cat > "$work/nuget/Consumer.csproj" <<'XML'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFrameworks>netstandard2.1;net10.0;net10.0-windows10.0.19041.0</TargetFrameworks>
    <EnableWindowsTargeting>true</EnableWindowsTargeting>
    <LangVersion>9.0</LangVersion>
    <RestoreAdditionalProjectSources>$(MSBuildProjectDirectory)/../feed</RestoreAdditionalProjectSources>
    <RestorePackagesPath>$(MSBuildProjectDirectory)/../packages</RestorePackagesPath>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="PulseLink.NET" Version="$(PulseLinkVersion)" />
    <PackageReference Include="PulseLink.NET.Bluetooth" Version="$(PulseLinkVersion)" Condition="'$(TargetFramework)' != 'netstandard2.1'" />
  </ItemGroup>
</Project>
XML
dotnet build "$work/nuget/Consumer.csproj" -c Release -p:PulseLinkVersion="$version"
jq -e --arg package "PulseLink.NET.Bluetooth/$version" '
    any(.targets | to_entries[];
        (.key | startswith("net10.0-windows")) and
        (.value[$package].compile | has("lib/net10.0-windows10.0.19041/PulseLink.Bluetooth.dll")))
' "$work/nuget/obj/project.assets.json" > /dev/null || {
    echo "The Windows consumer did not select the WinRT asset" >&2
    exit 1
}

for name in "$core" "$core.websocket"; do
    archive="artifacts/$name-$version.tgz"
    tar -xOzf "$archive" package/package.json > "$work/manifest.json"
    check_manifest "$name" < "$work/manifest.json"
    sample=MockDevice
    expected=(PulseLink{,.Core,.Protocol,.Transport,.Runtime,.Devices,.Testing})
    if [[ "$name" == "$core.websocket" ]]; then
        sample=RemoteDevices
        expected=(PulseLink.WebSockets)
    fi
    jq -e --arg sample "Samples~/$sample" 'any(.samples[]; .path == $sample)' "$work/manifest.json" > /dev/null
    source_path="Samples~/$sample/$sample.cs"
    tar -xOzf "$archive" "package/$source_path" > "$work/sample.cs"
    compare_release "$work/sample.cs" "unity/Packages/$name/$source_path"
    tar -tzf "$archive" > "$work/entries"
    [[ $(grep -c '\.dll$' "$work/entries") == "${#expected[@]}" ]] || {
        echo "Unexpected plugin count in $archive" >&2
        exit 1
    }
    for module in "${expected[@]}"; do
        project="src/$module"
        if [[ "$module" == PulseLink.Testing ]]; then project=testing; fi
        plugin="$work/unity/$module.dll"
        tar -xOzf "$archive" "package/Runtime/Plugins/$module.dll" > "$plugin"
        compare_release "$plugin" "$project/bin/Release/netstandard2.1/$module.dll"
    done
done

cat > "$work/unity/Consumer.csproj" <<'XML'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>netstandard2.1</TargetFramework>
    <LangVersion>9.0</LangVersion>
  </PropertyGroup>
  <ItemGroup>
    <Reference Include="PulseLink*.dll" />
    <PackageReference Include="Newtonsoft.Json" Version="13.0.3" />
  </ItemGroup>
</Project>
XML
dotnet build "$work/unity/Consumer.csproj" -c Release
