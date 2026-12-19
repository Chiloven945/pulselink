# Local device support

Rust, Kotlin/JVM, .NET and Zig use the same [protocol vectors](../spec/test-vectors/) and
[mock GATT scenarios](../spec/scenarios/gatt.json). The Java facade delegates to Kotlin. Run
`bash tools/harness.sh gatt all` to compare the six profiles.

| Device         | BLE name        | Harness selector | Commands covered by shared replay                             |
|----------------|-----------------|------------------|---------------------------------------------------------------|
| Coyote V2      | `D-LAB ESTIM01` | `v2`             | 11-bit intensity, both pulse channels, shutdown               |
| Coyote V3      | `47L121000`     | `v3`             | BF settings, absolute and relative B0, B1 feedback, stop      |
| PawPrints V1.1 | `47L120300`     | `paw11`          | No trigger, raw sensor, light, angle detection, reset         |
| PawPrints V1.0 | `47L120100`     | `paw10`          | No trigger and flashing light                                 |
| Civet V1       | `47L124000`     | `civet`          | Pressure reporting, orientation, reset, shutdown              |
| Opossum V1     | `47L127000`     | `opossum`        | Button reports, per-channel vibration and intensity, shutdown |

Real-device verification is tracked in [`hardware-matrix.md`](hardware-matrix.md). Until a row is
verified there, the support level is codec/mock only.

## Discovery

All four SDKs classify named devices by prefix. An unnamed advertisement with service
`0x180B` can identify a V2. Service `0x180C` is shared by V3, PawPrints, Civet and Opossum. Only a
targeted V3 scan offers unnamed `0x180C` candidates. Use the V3 connection method for those
candidates. The generic classifier leaves them unknown. Reconnection keeps the original device
identifier. See [V3 privacy broadcast](coyote-v3-privacy-broadcast.md).

## Coyote V2

- Service `0x180B` uses `0x1504` for intensity, `0x1505` for A and `0x1506` for B.
- 24-bit little-endian bitfields.
- Intensity `0..2047`; use `CoyoteV2Intensity`, not Coyote V3's `Intensity`.
- 3-byte `[X, Y, Z]` pulse parameters, valid for 100 ms.
- No B0/B1/BF or ACK. Use PWM_AB2 notifications to observe physical changes.

## Opossum

Enable button reports with the indicator command after connecting.

- `0x50` indicator/button reporting.
- `0xB0` 20-byte dual-channel vibration frames; 4 bytes per channel, every 25 ms.
- `0xB3` A/B intensity (`0xFF` = unchanged).
- `0xB2` display sync; only sent when negotiated MTU is at least 24.
- Notifications: `0xB3` intensity, `0xD0` button bitmask.

## Civet

Start reporting explicitly after connecting. The session stops it during shutdown.

- `0x50` starts/stops pressure reporting.
- `0x66` resets pressure and sets display orientation.
- `0xD0` 17-byte pressure notification; `i16` little-endian / 100 kPa.
- Use `Pressure::as_centi_kpa()` for exact values.

## PawPrints

- `0x50` 17-byte trigger configuration; **send a no-trigger config immediately after connecting**.
- `0x5F` reset parameter, `0x60` auto-detect angles, `0x70` shoulder lights.
- Notifications: `0x51` info/battery, `0x5A/0x5B/0x5C` trigger events,
  `0xD0` raw sensor data, `0xF1` angle ranges.

## V4 remote devices

The Rust client exposes typed snapshots.

```rust
use pulselink::ws::TypedRemoteSnapshot;

match handle.typed_snapshot() {
TypedRemoteSnapshot::Coyote(snapshot) => { /* intensity/status */ }
TypedRemoteSnapshot::Opossum(snapshot) => { /* mode/connectivity */ }
TypedRemoteSnapshot::Civet(snapshot) => { /* pressure/edge state */ }
TypedRemoteSnapshot::Unknown(snapshot) => { /* forward-compatible */ }
}
```

Coyote V2 remote devices use V4 pulse version 2 (3-byte frames); Coyote V3 and Opossum use version 3
(8-byte frames). Civet does not accept pulse operations.

## Safety

- Never use `Intensity` (0..200) as a Coyote V2 wire intensity.
- Device drivers do not automatically restore output after reconnect.
- V2 shutdown clears intensity and both pulse characteristics. PawPrints restores no trigger.
- Opossum shutdown writes zero vibration and zero intensity.
- Civet shutdown stops pressure reporting.
- Hardware tests are opt-in with `PULSELINK_HW=1`; output additionally requires
  `PULSELINK_HW_OUTPUT=1`.
