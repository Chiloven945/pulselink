#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/package-common.sh"

mkdir "$work/nuget" "$work/unity" "$work/feed"
cp artifacts/PulseLink.NET*."$version".nupkg "$work/feed/"
cp scripts/Consumer.cs "$work/nuget/"
cp scripts/Consumer.cs "$work/unity/"

cat > "$work/nuget/Consumer.csproj" <<'XML'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFrameworks>netstandard2.1;net10.0</TargetFrameworks>
    <LangVersion>9.0</LangVersion>
    <RestoreAdditionalProjectSources>$(MSBuildProjectDirectory)/../feed</RestoreAdditionalProjectSources>
    <RestorePackagesPath>$(MSBuildProjectDirectory)/../packages</RestorePackagesPath>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="PulseLink.NET" Version="$(PulseLinkVersion)" />
    <PackageReference Include="PulseLink.NET.Bluetooth" Version="$(PulseLinkVersion)" Condition="'$(TargetFramework)' == 'net10.0'" />
  </ItemGroup>
</Project>
XML
dotnet build "$work/nuget/Consumer.csproj" -c Release -p:PulseLinkVersion="$version"

for name in "$core" "$core.websocket"; do
    archive="artifacts/$name-$version.tgz"
    tar -xOzf "$archive" package/package.json | check_manifest "$name"
    tar -tzf "$archive" > "$work/entries"
    while IFS= read -r path; do
        [[ "$path" == *.dll ]] || continue
        plugin="$work/unity/${path##*/}"
        if [[ -e "$plugin" ]]; then
            echo "Duplicate Unity plugin ${path##*/}" >&2
            exit 1
        fi
        tar -xOzf "$archive" "$path" > "$plugin"
    done < "$work/entries"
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
