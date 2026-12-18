# Local devices

Reference PulseLink.NET.Bluetooth from a Linux net10.0 application or a Windows
net10.0-windows10.0.19041.0 application. Windows consumers need the Windows-specific TFM to select
the WinRT asset. Linux uses BlueZ through the system bus. Check radio state, OS permissions and
adapter access before scanning. These adapters have been compiled and await hardware verification.

```sh
PULSELINK_HW=1 dotnet run --project examples -- scan
PULSELINK_HW=1 dotnet run --project examples -- probe '<selected-id>'
```

Both commands target Coyote V3. The probe writes persistent zero soft limits, subscribes, reads the
battery, requests zero and waits for confirmation. It never requests nonzero output. Hardware access
in the examples requires explicit opt-in. Keep an independent physical stop available.

ScanAsync returns a batch. DiscoverAsync repeats scans until canceled. A profile scan uses the name
first, then the V3 service if no named V3 was found. Allow up to two scan windows. Unnamed 180C
candidates require manual identification since Civet, PawPrints and Opossum share this service. A
platform without access to raw advertisements must honor the native service filter. Use the SDK id
from the same central when connecting.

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

For custom backends implement IBluetoothCentral and IGattConnection. Report each characteristic's
actual capabilities, propagate disconnects and honor cancellation. Serialize writes and keep read
buffers alive until the callback returns. Dispose all subscriptions on link closure. Reconnection
creates a new link instance.
