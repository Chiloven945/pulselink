# WebSocket V4 controller

Start the [repository relay](../../docs/local-relay.md) on a trusted network. Run the example in a
private terminal:

```sh
dotnet run --project examples -- ws ws://127.0.0.1:8787/v4
```

Use an endpoint reachable from both peers. Prefer wss outside a trusted local test network. The
controller URL omits tid. GetPairingUri appends the private target id, and GetQrUri constructs the
QR redirect address. Never log these values or reuse them after disconnect.

WaitForAppAsync returns a currently attached app or waits for one. Apps lists all clients.
GetDevicesAsync requests a fresh device list. Device handles are scoped to their owning app and
slot. Read Snapshot for an immutable view, including a cloned Raw object with extension fields.
Snapshot updates replace all devices. Device patches add and remove slots, while slot patches
recursively merge nested properties and replace arrays. A removed handle cannot operate on a new
device that reuses the slot.

```csharp
var operation = await device.ResetIntensityAsync(Channel.A, cancellationToken);
var outcome = await operation.Completion;
```

The first await finishes sending. Completion reflects the app's terminal result (completed, cleared,
replaced or cancelled). OperationOptions allows priority, duration, immediate replacement and a
timeout override. The default response timeout is eight seconds. Long operations need an appropriate
override. Cancellation or timeout ends the local wait. Use ClearAsync to clear remote tasks for a
channel, slot or entire app. A clear response and each affected operation's completion arrive
independently.

Coyote V2 accepts three-byte frames. Coyote V3 and Opossum accept eight-byte frames. Civet exposes
pressure state. Unknown devices preserve their raw data. Only zero is a valid absolute set
operation. The transport uses System.Net.WebSockets, and AttachAsync accepts an already connected
WebSocket for custom transports.

AppDisconnected fails pending requests for that app. The controller exposes Completion, LastError,
CloseStatus and a stream of protocol errors. Each new controller session requires fresh pairing.
