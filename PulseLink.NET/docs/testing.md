# Verification

Run from PulseLink.NET with .NET 10. For the Rust round trip on Linux:

```sh
(cd ../pulselink-rs && cargo build --locked -p pulselink-relay)
export PULSELINK_RELAY_BIN="$PWD/../pulselink-rs/target/debug/pulselink-relay"
dotnet build -c Release
dotnet format whitespace --verify-no-changes --no-restore
dotnet test -c Release --no-build
dotnet run --project examples -c Release --no-build -- mock
dotnet test tests/PulseLink.Tests.csproj -p:TestStandard=true -c Release
```

TestStandard loads the prebuilt .NET Standard 2.1 DLLs in the .NET 10 test host. Rebuild the
solution after changing the library. The relay test starts a loopback-only process on an ephemeral
port, pairs a simulated app and verifies request routing. Without PULSELINK_RELAY_BIN this one test
is skipped. The other WebSocket tests use local TCP pairs with fragmented WebSocket messages. No
network service is required.

Protocol tests read the 11 canonical JSON files from ../../spec/test-vectors through MSBuild links.
Their 77 cases are discovered by id. Unsupported vector kinds fail. The remaining suites cover
packed data, signed sensor samples, initialization, timeouts, sequence wrap, priority stop,
disconnection, recovery, missed playback ticks, slot cache updates and RPC routing. Hardware access
is confined to the explicit
[scan and probe commands](bluetooth.md).

Use [packaging checks](release.md) to validate a clean NuGet consumer and C# 9 references. Unity
Editor and player verification follow [the Unity checklist](unity.md).
