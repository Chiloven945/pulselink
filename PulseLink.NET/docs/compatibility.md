# Compatibility and verification

| Component  | Target            | Local evidence                                                                   |
|------------|-------------------|----------------------------------------------------------------------------------|
| SDK        | .NET 10 on Linux  | Release build, shared vectors, mock sessions and loopback integration            |
| Shared SDK | .NET Standard 2.1 | Same suites hosted on .NET 10, C# 9 consumer build                               |
| Bluetooth  | Linux BlueZ       | Compiled, hardware pending                                                       |
| Bluetooth  | Windows WinRT     | Cross-compiled for Windows 10 19041, hardware pending                            |
| V4         | ClientWebSocket   | Linux loopback and Rust relay with a simulated app                               |
| Unity      | Unity 6 desktop   | UPM archives and C# 9 plugin references verified, Editor and Player runs pending |

A runtime API compatibility check on .NET 10 does not exercise Unity's runtime. Hardware results
belong in the [hardware matrix](../../docs/hardware-matrix.md). Apple desktop Bluetooth, mobile
Bluetooth and WebGL transports are outside this preview.
