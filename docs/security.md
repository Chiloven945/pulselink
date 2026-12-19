# Security

## Scope

The published `pulselink` SDK is a client library. The non-published `pulselink-relay` crate is a
local test relay for development; it is not a production relay, account system, or network
authentication service. Security properties depend on the DG-LAB app, relay, and Bluetooth stack in
use.

## Pairing credentials

A V4 `targetId` is a pairing credential. Treat it like a short-lived secret:

- do not log the full target id at `info` or `debug`;
- do not include it in crash reports;
- do not persist it across controller reconnects;
- display it only to the user who is pairing an app.

The SDK does not silently reconnect or reuse an old target id. A new controller connection receives
a new id and requires a new app pairing.

## Local relay

`pulselink-relay` listens on the LAN with no authentication or TLS by default.

- Use it only on a trusted network.
- The controller target id is a pairing secret; do not publish or log it outside the local pairing
  UI.
- Do not expose the relay directly to the internet. Put it behind a TLS tunnel or reverse proxy if a
  remote app must connect.
- Stop the relay when testing is finished.

## BLE output safety

Specify Coyote V3 limits explicitly when porting an application between SDKs. The .NET runtime
starts with zero output allowed. Rust, Kotlin/JVM and Zig default to a soft limit of 200 per
channel. The shared GATT replay sets its own limits on the mock device.

A dropped BLE connection can still leave device-side state; callers should use conservative soft
limits and provide an independent physical stop path where required.

## Memory and dependency safety

- The Rust workspace forbids `unsafe_code`; JVM code avoids `sun.*` and JDK-internal APIs.
- `cargo deny check` runs in Rust CI for advisories, bans, licenses, and sources.
- Rust TLS uses rustls with WebPKI roots; JVM TLS uses Ktor/CIO with the JDK trust store.
- Protocol modules/packages are sans-io and do not perform network or BLE I/O.

## Protocol notice

The DG-LAB Bluetooth protocol documentation states that commercial use of the protocol content
requires prior authorization from DG-LAB. The Apache-2.0 license covers the source code only; it
does not grant rights to DG-LAB protocols, trademarks, or device firmware.

## Reporting

Report security issues privately to the repository maintainers rather than in a public issue.
Include the affected crate/version, a minimal reproduction, and the expected impact.
