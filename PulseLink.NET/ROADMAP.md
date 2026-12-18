# PulseLink.NET roadmap

The 0.1.0 preview uses C# 14 for the SDK and C# 9 for Unity-facing scripts.
The [verification guide](docs/testing.md) describes reproducible checks.

| Phase | Delivered                                                          | Remaining verification                        |
|-------|--------------------------------------------------------------------|-----------------------------------------------|
| N0    | .NET 10 SDK, slnx, centralized NuGet versions, two library targets | Build on each CI host                         |
| N1    | Validated values, patterns, event streams                          | Profile allocations with production workloads |
| N2    | Coyote V3 codecs and canonical cases                               | Physical firmware variants                    |
| N3    | GATT interfaces, mock central and device discovery                 | Radio-specific filtering                      |
| N4    | Initialization, ACK, safety, scheduling, shutdown and reconnect    | Real timing and disconnect behavior           |
| N5    | Windows and Linux InTheHand adapters, opt-in zero probe            | Physical adapters and firmware                |
| N6    | V4 codec, RPC, device slots, pairing and Rust relay test           | Real app pairing                              |
| N7    | V2, PawPrints, Civet and Opossum codecs and sessions               | Hardware and additional canonical vectors     |
| N8    | Facade and command-line examples                                   | Platform-specific examples                    |
| N9    | Two UPM packages, C# 9 adapter and samples                         | Unity Editor, Mono and IL2CPP                 |
| N10   | CI, NuGet packaging and clean consumer verification                | Maintainer release review                     |

macOS native BLE, mobile native BLE plugins and WebGL networking are deferred. No physical platform
is marked verified until recorded in the hardware matrix.
