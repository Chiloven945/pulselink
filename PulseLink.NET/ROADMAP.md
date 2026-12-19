# PulseLink.NET roadmap

## Baseline · 0.1.0-preview.1

The SDK uses C# 14 for .NET 10 and .NET Standard 2.1. Unity consumes the precompiled .NET Standard
assemblies and compiles the adapter and samples as C# 9. The [verification guide](docs/testing.md)
describes reproducible checks.

| Phase | Delivered                                                          | Remaining verification                        |
|-------|--------------------------------------------------------------------|-----------------------------------------------|
| N0    | .NET 10 SDK, slnx, centralized NuGet versions, two library targets | Build on each CI host                         |
| N1    | Validated values, patterns, event streams                          | Profile allocations with production workloads |
| N2    | Coyote V3 codecs and canonical cases                               | Physical firmware variants                    |
| N3    | GATT interfaces, mock central and device discovery                 | Radio-specific filtering                      |
| N4    | Initialization, ACK, safety, scheduling, shutdown and reconnect    | Real timing and disconnect behavior           |
| N5    | Windows and Linux InTheHand adapters, opt-in zero probe            | Physical adapters and firmware                |
| N6    | V4 codec, RPC, device slots, pairing and Rust relay test           | Real app pairing                              |
| N7    | V2, PawPrints, Civet and Opossum codecs and sessions               | Hardware and firmware variants                |
| N8    | Facade and command-line examples                                   | Desktop examples on real adapters             |
| N9    | Two UPM packages, C# 9 adapter and samples                         | Unity Editor, Mono and IL2CPP                 |
| N10   | CI, NuGet packaging and clean consumer verification                | Maintainer release review                     |

## Next preview

| Phase | Implementation                                                                                  | Verification                                                                                |
|-------|-------------------------------------------------------------------------------------------------|---------------------------------------------------------------------------------------------|
| N11   | [Resumable playback and timing](docs/runtime.md)                                                | Mock GATT, controlled clock and stop races on both targets                                  |
| N12   | [Live and batch discovery](docs/bluetooth.md)                                                   | Mock scans and cancellation, physical radio checks in N15                                   |
| N13   | [Shared vectors](../spec/test-vectors/README.md) and [V4 pulse encodings](docs/websocket-v4.md) | 109 protocol cases, loopback RPC and Rust relay                                             |
| N14   | [Playback profile](docs/testing.md) and [package verification](docs/release.md)                 | Linux and cross-target WinRT consumer verified locally, Windows and macOS host runs pending |

### N11 · Coyote V3 playback and stop

- Keep the [existing contract](docs/runtime.md) for `PlayAsync` and session-level `PauseAsync`. Add
  an opt-in playback handle with completion, loop index, next frame, pause and resume. Both entry
  points share one scheduler and writer.
- On handle pause, wait for any in-flight write and send silence. Preserve the next unplayed 100 ms
  frame, including across loop boundaries. Exclude paused time from the playback clock. Surface a
  failed silence write and prevent resume on that handle.
- Require explicit resume on the same connection and recheck observed intensity and limits.
  Replacement, stop, disconnect and disposal invalidate the handle. Reconnection never replays old
  commands. Only a matching zero acknowledgement confirms a successful `StopAsync`.
- Report skipped frames and measured delay. Keep the existing timeout and silence behavior when lag
  exceeds the configured threshold.

**Acceptance.** Use the controllable clock and mock GATT writes to pause during a blocked write,
resume after a long delay, cross a loop boundary and race resume against stop or disconnect. Verify
frame order, completion, silence and rejection of stale handles on both library targets.

### N12 · Discovery and desktop Bluetooth

- Preserve batch scans and third-party `IBluetoothCentral` implementations. Offer an optional
  advertisement stream through a separate capability, with polling for batch-only adapters.
- Report new and changed devices by ID. Suppress unchanged repeats within a scan. In the new V3
  discovery stream, surface unnamed `180C` advertisements as candidates requiring manual
  identification, even when a named V3 is present. Never connect automatically.
- Add Linux and Windows examples covering adapter availability, explicit selection, cancellation and
  the zero-output probe. Explain that the V3 probe writes persistent BF settings.

**Acceptance.** Verify mixed named and anonymous advertisements, a candidate gaining a name,
duplicate packets, cancellation and a second scan after disposal. Check that stopping enumeration
releases the native scan and callbacks. Verify the polling path using a batch-only central.

### N13 · Protocol coverage and V4 interoperability

- Add [shared vectors](../spec/test-vectors/README.md) for Coyote V2 packed channels, PawPrints 1.0
  and 1.1 messages, signed Civet pressure and Opossum vibration and display packets. Include
  boundary values and malformed packets. Review expected bytes against the protocol summaries.
- Update the .NET vector reader alongside each suite. Check affected Rust and JVM consumers using
  the [synchronization rules](../spec/README.md). Keep unknown vector kinds visible as failures.
- Preserve hexadecimal output by default. Allow numeric byte arrays in `AppendPulseAsync` and
  validate both representations before sending. Exercise slot reuse, late replies after timeout, app
  disconnects and clearing an operation while its completion is pending.

**Acceptance.** Run the existing and new cases against both library targets. Inspect outbound V4
messages for three-byte and eight-byte frames in both formats. Verify rejection before send for
invalid widths and ensure a late reply cannot complete another request.

### N14 · Performance, CI and packaging

- Measure scheduler delay, skipped frames, allocations and GC activity during sustained mock
  playback with concurrent ACKs and slow subscribers. Record host, runtime, duration and p50, p95
  and maximum delay. Establish a baseline before setting regression thresholds.
- Run the [CI matrix](../.github/workflows/dotnet-ci.yml) on Linux, Windows and macOS, including the
  Rust relay on Linux. Exercise a Windows-targeted NuGet consumer that selects the WinRT asset.
- Build from a clean checkout and use the [Bash packaging checks](docs/release.md). Compare packaged
  assemblies with the corresponding Release outputs so stale same-version packages fail
  verification. Check both Unity samples and the dependency between the two UPM packages.

**Acceptance.** All three hosts pass the automated checks. Eight NuGet packages and two UPM archives
come from the same build, and the isolated consumers compile. A deliberately stale assembly is
detected by the packaging script.

## Release candidate

### N15 · Physical devices, official app and Unity

| Environment                                    | Checks                                                                                         | Evidence                                                                  |
|------------------------------------------------|------------------------------------------------------------------------------------------------|---------------------------------------------------------------------------|
| Linux BlueZ and Windows WinRT                  | Opt-in V3 scan, identification, battery, zero probe, ACK, disconnect and reconnect             | OS, adapter, firmware, broadcast mode and result                          |
| V2, both PawPrints versions, Civet and Opossum | Model-specific initialization, notifications and shutdown, including Opossum MTU handling      | Separate result for each tested model and platform                        |
| Official app and Rust relay                    | Fresh pairing, device list, updates, operation completion, clear and disconnect                | App and relay versions, redacted results                                  |
| Unity 6 desktop                                | Import both packages, run both samples and Play Mode tests, change scenes and pause repeatedly | Editor version, OS, Mono and IL2CPP player results with stripping enabled |

Keep hardware checks opt-in and zero-output by default. Record physical runs in the
[hardware matrix](../docs/hardware-matrix.md) and update [compatibility](docs/compatibility.md)
only for tested combinations. Track Editor and player results separately from the .NET 10 test host.
Follow the [Unity checklist](docs/unity.md) for lifecycle and main-thread checks.

### N16 · Release review

Review public API changes, compatibility results and known limitations. Resolve failures in
advertised support or narrow the supported matrix. Align NuGet and Unity versions, refresh the
changelog and examples, and repeat N14 for the final candidate. Publication remains a separate
maintainer action.

## Later platform work

Evaluate a separate Unity desktop BLE package implementing `IBluetoothCentral` and
`IGattConnection`. Start with a single desktop player and verify scan, cancellation, GATT, shutdown
and IL2CPP compatibility before expanding support. The .NET 10 desktop Bluetooth assembly cannot
serve as a Unity .NET Standard plugin. Keep mock and V4 users independent of native plugins. macOS
native BLE, Android and iOS BLE plugins and WebGL networking remain deferred.
