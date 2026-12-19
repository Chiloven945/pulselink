# Local devices

Reference PulseLink.NET.Bluetooth from a Linux net10.0 application or a Windows
net10.0-windows10.0.19041.0 application. Windows consumers need the Windows-specific TFM to select
the WinRT asset. Linux uses BlueZ through the system bus. Check radio state, OS permissions and
adapter access before scanning. These adapters have been compiled and await hardware verification.

```sh
PULSELINK_HW=1 dotnet run --project examples -- scan
PULSELINK_HW=1 dotnet run --project examples -- watch
PULSELINK_HW=1 dotnet run --project examples -- probe '<selected-id>'
```

All three commands target Coyote V3. The probe writes persistent zero soft limits, subscribes, reads
the battery, requests zero and waits for confirmation. It never requests nonzero output. Hardware
access in the examples requires explicit opt-in. Keep an independent physical stop available.

ScanAsync returns a batch. DiscoverAsync repeats scans until canceled. A profile scan uses the name
first, then the V3 service if no named V3 was found. Allow up to two scan windows. Unnamed 180C
candidates require manual identification since Civet, PawPrints and Opossum share this service. A
platform without access to raw advertisements must honor the native service filter. Use the SDK id
from the same central when connecting.

Use `watch` on Linux or in Git Bash on Windows. Enable the Bluetooth adapter first. On Linux, check
that BlueZ is running and the current user can access the system bus. On Windows, use the Windows
target above and allow Bluetooth access. Stop with Ctrl+C. Only run `probe` after manually
identifying the selected V3. It searches for that specific ID for up to ten seconds.

```csharp
await foreach (var item in client.WatchAsync(DeviceProfiles.CoyoteV3, cancellationToken))
    Console.WriteLine($"{item.Id.Value} {item.Name} candidate={item.IsCandidate}");
```

`WatchAsync` uses the optional `IAdvertisementSource` capability. The desktop adapter buffers up to
256 recent advertisements. Batch-only adapters poll using two-second windows. V3 watches include
anonymous candidates even when named devices are present. Each enumeration reports new or changed
identities once per change. A missing name on a later packet preserves the known name. Break out of
the loop or cancel to release the scanner before starting another scan.

| Device                | Session          | Entry points                                                           |
|-----------------------|------------------|------------------------------------------------------------------------|
| Coyote V3             | CoyoteV3Session  | SetIntensityAsync, AdjustIntensityAsync, PlayAsync, ConfigureAsync     |
| Coyote V2             | CoyoteV2Session  | SetIntensityAsync, PulseAsync, IntensityChanges                        |
| PawPrints 1.0 and 1.1 | PawPrintsSession | ConfigureAsync, DetectAnglesAsync, SetLightAsync, FlashAsync, Messages |
| Civet                 | CivetSession     | ReportAsync, ConfigureAsync, Reports                                   |
| Opossum               | OpossumSession   | SetIndicatorAsync, VibrateAsync, PlayAsync, SyncDisplayAsync, Buttons  |

The V2 command takes two CoyoteV2Intensity values (0–2047) and sends a three-byte PWM packet.
PulseAsync sends one 100 ms pulse. V2 physical changes arrive through notifications. Civet pressure
is retained as signed hundredths of a kPa. PawPrints starts and stops with the no-trigger
configuration. Opossum playback selects a frame every 25 ms and clears vibration on completion.
Display synchronization requires a known MTU of at least 24. The V3 safety policy applies to V3
only. Callers control accessory and remote limits.

## Reading device state

Use `RefreshBatteryAsync` on sessions with a readable battery characteristic. A notification
received during a read wins over the older read result. Accessory sessions publish
`BatteryChanges`. V3 includes battery changes in its state stream.

- V2 exposes the latest written or reported `Intensity` pair. `SetChannelIntensityAsync` keeps the
  other channel at its last known wire value, defaulting to zero. V2 writes receive no ACK.
- PawPrints `Snapshot` retains the latest info, sensor reading, activation, deactivation, parameter
  change and angles separately.
- Civet `LatestReport` includes the color and signed pressure. Read `Pressure.CentiKpa` for the
  exact fixed-point value.
- Opossum exposes `LatestButtons` and `ReportedIntensity`. `SetChannelIntensityAsync` uses the
  unchanged marker for the other channel. `VibrateChannelAsync` preserves the last frame on the
  other channel. Stopping or finishing playback clears the vibration pair.

## Custom backends

For custom backends implement IBluetoothCentral and IGattConnection. Report each characteristic's
actual capabilities, propagate disconnects and honor cancellation. Serialize writes and keep read
buffers alive until the callback returns. Dispose all subscriptions on link closure. Reconnection
creates a new link instance.
