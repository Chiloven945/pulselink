# Packaging

Build from the PulseLink.NET directory with the .NET 10 SDK, Bash, jq, tar and either sha256sum or
shasum. On Windows, use Git Bash. Run the [verification suite](testing.md) before packaging.

```sh
dotnet build -c Release
dotnet pack -c Release --no-build -o artifacts
bash scripts/pack-unity.sh
bash scripts/verify-packages.sh
```

The eight NuGet packages include symbols, XML documentation, license metadata and the SDK README.
The WebSocket package references Newtonsoft.Json. The Bluetooth package chooses the platform
assembly using its TFM. The testing helper is packaged only with the Unity demo. Build output under
artifacts is ignored by Git.

The Unity packer checks package versions against Directory.Build.props and generates stable plugin
metadata before creating two UPM tarballs. The verifier builds a C# 9 consumer from local NuGet
packages in an isolated directory, then extracts the Unity plugins and compiles the consumer
directly against those DLLs. NuGet access may be required to restore third-party dependencies. This
checks binary compatibility only.

For a new release update Directory.Build.props, both Unity manifests and their mutual dependency,
then refresh examples, compatibility records and the changelog. Packaging runs locally. Publication
is a separate maintainer action.
