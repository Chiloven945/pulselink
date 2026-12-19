# Testing

## Shared harness

From the repository root, run `bash tools/harness.sh` to open a terminal menu. The harness uses
simulated GATT links and local WebSocket servers. A non-interactive run with no arguments selects
the full suite. Each SDK runs in a separate process. A failure prints the native test log, and the
harness finishes the remaining SDKs before exiting with a nonzero status.

```bash
bash tools/harness.sh gatt all
bash tools/harness.sh gatt jvm v3
bash tools/harness.sh gatt zig ./my-scenario.json
bash tools/harness.sh vectors all
bash tools/harness.sh runtime rust
bash tools/harness.sh ws dotnet
bash tools/harness.sh all all
```

| Suite     | What runs                                                                                        |
|-----------|--------------------------------------------------------------------------------------------------|
| `gatt`    | Shared mock BLE scenarios for V2, V3, PawPrints 1.0 and 1.1, Civet and Opossum                   |
| `vectors` | All six protocol families under [spec/test-vectors](../spec/test-vectors/)                       |
| `runtime` | SDK-specific session, playback, discovery and safety tests                                       |
| `ws`      | WebSocket tests, including the Rust relay and the Zig loopback smoke test on supported systems   |
| `all`     | Each SDK's native test suite, both .NET library targets and the Zig loopback smoke test on Linux |

SDK selectors are `rust`, `jvm`, `dotnet`, `zig` and `all`. Install the selected toolchains using
their project READMEs. The JVM runner uses the Gradle wrapper. A single-device run needs `jq`. Rust
uses a test-only vector copy for Cargo packaging. The harness compares it with the canonical
directory before the Rust vector and full suites. Run
`bash pulselink-rs/scripts/sync-vectors.sh` to update the copy.

For `ws all` and `all all` the harness builds the repository relay for .NET. For a .NET-only run,
set `PULSELINK_RELAY_BIN` to the local relay executable to include that integration test. The .NET
Standard 2.1 run loads the library assemblies on .NET 10. Unity player testing remains a separate
step.

## GATT replay

Choose `v2`, `v3`, `paw10`, `paw11`, `civet` or `opossum` as the third argument. The input
is [gatt.json](../spec/scenarios/gatt.json). To try a change, copy a scenario into a JSON array in a
separate file and pass its path as the third argument.

Each entry has a BLE advertisement name and ordered steps. Each SDK connects through its own device
API and compares every write since the previous step with the expected characteristic and payload.
The terminal shows expected writes after → and injected B1 notifications after ←. The `connected`
step checks initialization writes. V3 uses initial limits of 20 on each channel, then changes B's
limit to 15. The first B1 reports 9 after a request for 10 so the next relative operation can
exercise device feedback. The `stop` step awaits confirmation. The other models end with `shutdown`
and check the complete sequence of stop writes. The Opossum link reports MTU 23 to exercise
operation without a display sync.

## Hardware tests

Hardware tests are `#[ignore]` by default and gated by environment variables:

```bash
PULSELINK_HW=1 cargo test -p pulselink-integration-tests --test hardware -- --ignored
```

The default hardware probe only scans, connects, reads battery, subscribes, and writes a low BF soft
limit. Actual stimulation requires an explicit opt-in.

`pulselink-lab` is the interactive test bench. Output is disabled by default; press `Space` to
enable it, `F12` for emergency stop, and `:` for commands. The worker can be driven by `MockBackend`
tests without a terminal, and the UI is rendered with `ratatui::backend::TestBackend` in unit tests.
