# Unity 6 setup

Build the solution in Release, then run `bash scripts/pack-unity.sh` from PulseLink.NET. In Package
Manager choose **Install package from tarball** and select
`artifacts/top.chiloven.pulselink-0.1.0-preview.1.tgz`. Install the WebSocket tarball second if
needed. Use .NET Standard 2.1 API compatibility. Source directories under unity/Packages are inputs
for the packer and omit the compiled plugins.

The core package ships the .NET Standard assemblies and mock transport. Desktop InTheHand backends
are separate. Provide an IBluetoothCentral implementation for native Bluetooth inside a player. The
V4 package uses Unity's Newtonsoft Json 3.2.2 package and ClientWebSocket. Target desktop first.
WebGL and phone Bluetooth plugins are outside this preview.

## Scenes

Import the **Mock device and playback** sample and attach MockDevice to a GameObject. It adds
PulseLinkLifetime automatically. Enter Play Mode to observe the session on the mock link. For V4,
import **Remote devices**, add RemoteDevices and set Endpoint to a reachable relay. The sample
displays the private pairing URI on screen until an app attaches.

Use PulseLinkLifetime on the Unity main thread. Capture its Token before connecting. OwnAsync takes
ownership of the resulting session and disposes late results if the scene has already closed.
CaptureDispatcher returns a callback for posting state changes to Update. Dispose resources in
reverse registration order. Await ShutdownAsync before an intentional scene change. Disable, pause
and quit initiate best-effort disposal. On resume explicitly connect again. A player may terminate
before asynchronous cleanup finishes.

## Verification

To run the included tests, add `top.chiloven.pulselink` to the project manifest's
`testables` array and use the Play Mode tab of the Unity Test Runner with the Unity Test Framework
installed.

The SDK uses C# 14 to compile the plugins. The adapter and samples use C# 9. For each supported
player target, test package import, Play Mode with domain reload disabled, scene changes, repeated
pause and resume, mock playback and V4 pairing. Repeat on Mono and IL2CPP with stripping enabled.
Record Editor version, player backend and outcome separately. Editor, IL2CPP and hardware behavior
require platform verification.
