# Documentation

This directory covers behavior shared by Rust, Kotlin/JVM, .NET and Zig.

| Document                                                           | Purpose                                                         |
|--------------------------------------------------------------------|-----------------------------------------------------------------|
| [`architecture.md`](architecture.md)                               | Monorepo architecture and module boundaries                     |
| [`devices.md`](devices.md)                                         | All supported DG-LAB devices and protocol notes                 |
| [`hardware-matrix.md`](hardware-matrix.md)                         | Real-device verification records                                |
| [`platforms.md`](platforms.md)                                     | Linux, macOS, and Windows BLE notes                             |
| [`security.md`](security.md)                                       | Pairing credentials, BLE output safety, dependency policy       |
| [`testing.md`](testing.md)                                         | Running the shared test harness and writing mock GATT scenarios |
| [`local-relay.md`](local-relay.md)                                 | Local DG-LAB V4 WebSocket relay                                 |
| [`coyote-v3-privacy-broadcast.md`](coyote-v3-privacy-broadcast.md) | Coyote V3 unnamed-advertisement fallback                        |
| [`jvm.md`](jvm.md)                                                 | JVM implementation entry point                                  |

Implementation-specific documentation stays with the implementation:

- Rust: [`pulselink-rs/docs/`](../pulselink-rs/docs/)
- JVM: [`pulselink4j/docs/`](../pulselink4j/docs/)
- .NET and Unity: [`PulseLink.NET/docs/`](../PulseLink.NET/docs/)
- Zig: [`pulselink.zig/README.md`](../pulselink.zig/README.md)

Protocol facts and cross-language test vectors live in [`spec/`](../spec/).
