# PulseLink.NET

C# SDK for DG-LAB local devices and the V4 WebSocket controller. This preview builds for .NET 10 and
.NET Standard 2.1. The optional desktop Bluetooth package targets Linux (.NET 10)
and Windows (`net10.0-windows10.0.19041.0`). Unity uses the .NET Standard DLLs.

## Build and verify

From `PulseLink.NET/` with the .NET 10 SDK. Packaging also requires Bash, jq, tar, unzip, cmp and
either sha256sum or shasum. On Windows, use Git Bash.

```sh
dotnet build -c Release
dotnet test -c Release --no-build
dotnet run --project examples -c Release --no-build -- mock
dotnet pack -c Release --no-build -o artifacts
bash scripts/pack-unity.sh
bash scripts/verify-packages.sh
```

The Rust relay test runs when `PULSELINK_RELAY_BIN` points to a built relay executable.
See [verification](docs/testing.md) for both assembly targets.

## Install from a local build

Use `artifacts` as a NuGet source alongside nuget.org. Reference `PulseLink.NET` for the client
facade, plus `PulseLink.NET.Bluetooth` for desktop BLE. Remote-only applications can reference
`PulseLink.NET.WebSockets`. The standalone binary codecs are in
`PulseLink.NET.Protocol`. All preview packages use the same version.

## Local devices

```csharp
using PulseLink;
using PulseLink.Bluetooth;
using PulseLink.Devices;

await using var client = new PulseLinkClient(new BluetoothBackend());
var results = await client.ScanAsync(DeviceProfiles.CoyoteV3, TimeSpan.FromSeconds(5));
foreach (var item in results)
    Console.WriteLine($"{item.Id.Value} {item.Name} candidate={item.IsCandidate}");
```

Explicitly select a device before connecting. V3 initialization writes persistent BF settings with
**both soft limits set to zero by default**. The host policy also defaults to zero. The following
code uses a selected V3 result and requests a confirmed stop.

```csharp
await using var session = await client.ConnectCoyoteV3Async(selected);
Console.WriteLine(session.State.Battery?.Value);
await session.StopAsync();
```

Use `ConnectAsync` for Coyote V2, PawPrints V1.0 and V1.1, Civet and Opossum. The resulting session
exposes model-specific commands. See [local sessions](docs/bluetooth.md) and
[V3 runtime](docs/runtime.md). All physical devices remain unverified for this preview.

## V4 remote devices

```csharp
using PulseLink.WebSockets;

await using var controller = await PulseLinkSocket.ConnectAsync(new Uri("ws://127.0.0.1:8787/v4"));
var privatePairingUri = controller.GetPairingUri();
var app = await controller.WaitForAppAsync();
foreach (var device in await app.GetDevicesAsync())
    Console.WriteLine($"{device.SlotId} {device.Name} {device.Type}");
```

Show the pairing URI only to the pairing user. Use a reachable trusted relay address for a phone.
See [V4](docs/websocket-v4.md), [examples](examples/Program.cs) and [Unity](docs/unity.md).

## Distribution

[Compatibility](docs/compatibility.md) · [Architecture](docs/architecture.md) · [Roadmap](ROADMAP.md) · [Packaging](docs/release.md)

Apache-2.0 covers this SDK's source code. DG-LAB states that commercial use of its protocol content
requires prior authorization. The code license grants no rights to DG-LAB protocols, trademarks or
firmware.
