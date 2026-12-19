# pulselink.zig

Zig implementation of the `pulselink` SDK for DG-LAB devices.

The SDK provides local BLE sessions for Coyote V2 and V3, PawPrints, Civet and Opossum,
plus a DG-LAB V4 WebSocket controller.

## Status

- Linux and Windows BLE through [Zig-BLE](https://github.com/AritoUser/Zig-BLE)
- macOS BLE is deliberately unsupported in 0.1
- Coyote V2 PWM, PawPrints triggers and sensors, Civet pressure and Opossum vibration
- Coyote V3 B0/B1/BF/battery/frequency codecs
- Coyote V3 session runtime with ACK, 100 ms scheduling, safety, and reconnect
- DG-LAB V4 WebSocket controller through
  [websocket.zig](https://github.com/karlseguin/websocket.zig)
- WebSocket is verified on Linux; Windows WebSocket support depends on websocket.zig's `std.Io`
  network backend and is not yet verified
- Protocol tests read the canonical `../spec/test-vectors` files directly;
  there is no vendored copy
- Zig 0.17.1, MIT/Apache-2.0 compatible dependencies

## Modules

| Module                | Purpose                                                     |
|-----------------------|-------------------------------------------------------------|
| `pulselink`           | facade: core, pattern, protocol, transport, runtime, device |
| `pulselink_ble`       | Linux BlueZ / Windows WinRT BLE adapter                     |
| `pulselink_ws`        | DG-LAB V4 WebSocket controller                              |
| `pulselink_core`      | domain types and state                                      |
| `pulselink_pattern`   | pulse timelines and patterns                                |
| `pulselink_protocol`  | wire codecs for five BLE device families and WebSocket V4                             |
| `pulselink_transport` | local device SPI and mock backend                           |
| `pulselink_runtime`   | Coyote V3 session actor                                     |
| `pulselink_device`    | device profiles and client                                  |

## Build

```bash
zig build test
zig build ble-probe
zig build ws-smoke
```

## Quick start

```zig
const std = @import("std");
const pl = @import("pulselink");
const ble = @import("pulselink_ble");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    var backend = try ble.Backend.init(io, gpa, .{});
    defer backend.deinit(io);

    var devices_arena = std.heap.ArenaAllocator.init(gpa);
    defer devices_arena.deinit();

    const client = pl.DeviceClient.init(backend.central());
    const devices = try client.scanProfile(
        io,
        devices_arena.allocator(),
        pl.coyote_v3,
        .fromSeconds(5),
    );
    if (devices.len == 0) return error.DeviceNotFound;
    defer pl.freeScanResults(devices_arena.allocator(), devices);

    var session = try client.connectCoyoteV3(io, gpa, devices[0], .{});
    defer session.deinit(io);
}
```

`Backend` is blocking at the transport boundary. The runtime runs its own
`std.Io` actor and does not expose Zig-BLE types.

## Other device sessions

Use `client.scanProfile` with `pl.profile.coyote_v2`, `pl.profile.paw_prints`,
`pl.profile.civet` or `pl.profile.opossum`. Pass a selected result to
`client.connectAccessory(io, device)` and defer `session.deinit(io)`. A session has one owner.
Call `session.next(io)` to read its typed notifications and update the V2 wire levels or
PawPrints battery. Enable Civet reporting with `reportPressure` and Opossum buttons with
`indicator`. Use `shutdown` to await all stop writes and observe errors before freeing the link.

## WebSocket API notes

`AppClient` is a reference-counted handle: call `deinit(io)` when done. Device
cache reads return owned `DeviceSnapshot` values and must also be deinitialized.
These rules keep cached slices and detached app handles alive independently of
the socket read loop.

## Verification

See [`docs/verification.md`](docs/verification.md). The real-device Coyote V3 ACK/playback record is
still pending; runtime tests currently use the mock transport.

## Dependencies

- `Zig-BLE` v2.0.0-rc.1 (MIT)
- `websocket.zig` commit `6f922949fc8c4a4ee185bf912fc5a3f290aa233e` (MIT)

The dependency boundary is enforced by `scripts/check-boundaries.sh`.

## Protocol notice

The DG-LAB Bluetooth protocol documentation states that commercial use of the protocol content
requires prior authorization from DG-LAB. The Apache-2.0 license covers this repository's code only.
