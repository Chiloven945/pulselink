# Verification record

## Automated

- `zig build test` — all modules, six protocol families and mock GATT scenarios.
- `zig build test-device` — discovery and device sessions. Use `-Dscenarios=/path/to/file.json` for
  a custom replay.
- `zig build check` — all public modules.
- `zig build check -Dtarget=x86_64-windows` — Windows compile.
- `zig build check -Dtarget=aarch64-macos` — macOS compile (BLE is an
  `Unsupported` stub there).
- `zig build ws-smoke` — local WebSocket server: hello, target id, device list,
  `device.op` completion.
- `zig build ble-probe` — real BlueZ scan on Linux.

## Hardware

| Date       | Platform      | Device                  | Result                                  |
|------------|---------------|-------------------------|-----------------------------------------|
| 2026-12-10 | Linux, BlueZ  | Generic BLE advertisers | Scan, RSSI, names, service UUIDs        |
| —          | Linux/Windows | Coyote V3               | Not yet verified with a physical device |

The Coyote V3 session path is exercised with `MockBackend`/`MockLink`: B0 writes, BF settings, B1
acknowledgement, ACK timeout, stop, pattern playback, and shutdown. A physical Coyote V3 run still
needs to be recorded before tagging 0.1.0.

## Known limitation

`websocket.zig`'s `std.Io` network client currently compiles on Linux and macOS, but not on the
Windows target. The V4 WebSocket controller is therefore verified on Linux only; Windows BLE is
compiled and ready for hardware testing.
