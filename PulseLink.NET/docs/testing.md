# Verification

Run from PulseLink.NET with .NET 10. For the Rust round trip on Linux:

```sh
(cd ../pulselink-rs && cargo build --locked -p pulselink-relay)
export PULSELINK_RELAY_BIN="$PWD/../pulselink-rs/target/debug/pulselink-relay"
dotnet build -c Release
dotnet test -c Release --no-build
dotnet run --project examples -c Release --no-build -- mock
dotnet test tests/PulseLink.Tests.csproj -p:TestStandard=true -c Release
```

TestStandard loads the prebuilt .NET Standard 2.1 DLLs in the .NET 10 test host. Rebuild the
solution after changing the library. The relay test starts a loopback-only process on an ephemeral
port, pairs a simulated app and verifies request routing. Without PULSELINK_RELAY_BIN this one test
is skipped. The other WebSocket tests use local TCP pairs with fragmented WebSocket messages. No
network service is required.

Protocol tests read the 15 canonical JSON files from ../../spec/test-vectors through MSBuild links.
Their 109 cases include 35 Coyote V3 cases, 42 V4 cases and eight each for Coyote V2, PawPrints,
Civet and Opossum. Unsupported vector kinds fail. The remaining suites cover packed data, signed
sensor samples, initialization, timeouts, sequence wrap, priority stop, disconnection, recovery,
missed playback ticks, slot cache updates and RPC routing. Hardware access is confined to the
explicit
[scan, watch and probe commands](bluetooth.md).

Use [packaging checks](release.md) to validate a clean NuGet consumer and C# 9 references. Unity
Editor and player verification follow [the Unity checklist](unity.md).

## Mock playback profile

Run `dotnet run --project examples -c Release --no-build -- profile 60`. Choose 1–3600 seconds.
After warmup the example schedules silent frames at 100 ms intervals, requests a zero intensity ACK
every 50 ms and blocks a state subscriber for 150 ms per update. The JSON result includes
process-wide allocations, including the mock and instrumentation, and GC counts by generation. Delay
is measured at the writer before sending. The timing subscriber is separate from the slow state
subscriber. Missing timing samples fail the run.

The local baseline uses a Release build on Fedora Linux 45 x64 with .NET 10.0.15.

| Duration | Frames | Skipped | ACKs | p50      | p95      | Maximum  | Allocated   | Gen 0, 1, 2 |
|----------|--------|---------|------|----------|----------|----------|-------------|-------------|
| 60.004 s | 600    | 0       | 1200 | 0.549 ms | 1.813 ms | 8.721 ms | 1,961,248 B | 0, 0, 0     |

CI runs a ten-second sample per host. Compare repeated runs on the same host before choosing
regression thresholds. Physical radio latency requires a separate hardware run.
