# Module boundaries

SDK projects compile C# 14 for both .NET Standard 2.1 and .NET 10. The compiler compatibility type
in src/IsExternalInit.cs enables record and init metadata on the older reference surface. The Unity
adapter compiles separately as C# 9.

| Assembly             | Dependencies                     | Owns                                                          |
|----------------------|----------------------------------|---------------------------------------------------------------|
| PulseLink.Core       | BCL                              | Channel values, state, patterns, ordered event delivery       |
| PulseLink.Protocol   | Core                             | Binary packets, validation and unit conversion                |
| PulseLink.Transport  | Core                             | Central, advertisements, GATT addresses and link contracts    |
| PulseLink.Runtime    | Protocol, Transport              | Coyote V3 state, write sequencing, ACK, playback and recovery |
| PulseLink.Devices    | Runtime                          | Device profiles and accessory sessions                        |
| PulseLink.Bluetooth  | Transport, InTheHand.BluetoothLE | Linux and Windows adapters                                    |
| PulseLink.WebSockets | Protocol, Newtonsoft.Json        | V4 JSON codecs, controller, per-app RPC and slot registry     |
| PulseLink            | Devices, WebSockets              | Local scan and connection API                                 |
| PulseLink.Testing    | Transport                        | Mock central, GATT link and notification injection            |

Binary codecs only read and write memory. The V4 packet validator lives in the WebSocket assembly to
keep JSON out of local-device applications. Both use the repository specification. Choose the
individual packages if dependency size matters. The facade's NuGet dependencies include V4, while
its public local client uses only the device assemblies.

The caller owns the central through PulseLinkClient and disposes each session first. Each V3 session
has one command writer, one pending intensity request, an independent elapsed-time scheduler and an
isolated generation of cancelable work per connection. WebSocket controllers have a receive loop and
a serialized sender. Each AppClient owns its pending requests and device slots. The SDK never
reconnects the controller implicitly.

EventStream supports callbacks and independent async enumerators. Each queue retains up to 64 recent
updates. On overflow the oldest update is discarded. Consult the session or device snapshot for
authoritative state. Subscribers run outside protocol locks and should dispatch UI updates to the
main thread.
