using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text;
using PulseLink.Protocol.Coyote.V2;
using PulseLink.WebSockets;
using PulseLink.WebSockets.Protocol;

namespace PulseLink.Tests;

[TestClass]
public sealed class SocketTests
{
    public TestContext TestContext { get; set; }

    private static async Task Send(WebSocket socket, string json)
    {
        var data = Encoding.UTF8.GetBytes(json);
        await socket.SendAsync(
            data.AsMemory(0, 1),
            WebSocketMessageType.Text,
            false,
            CancellationToken.None);
        await socket.SendAsync(
            data.AsMemory(1),
            WebSocketMessageType.Text,
            true,
            CancellationToken.None);
    }

    private static async Task<JObject> Read(WebSocket socket)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        var buffer = new byte[8192];
        var result = await socket.ReceiveAsync(buffer.AsMemory(), timeout.Token);
        Assert.IsTrue(result.EndOfMessage);
        return V4.Parse(Encoding.UTF8.GetString(buffer, 0, result.Count));
    }

    private static async Task WithRelay(
        Func<WebSocket, PulseLinkSocket, Task> test,
        int timeoutMs = 3000)
    {
        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        using var client = new TcpClient();
        await client.ConnectAsync((IPEndPoint)listener.LocalEndpoint);
        using var server = await listener.AcceptTcpClientAsync();
        server.NoDelay = true;
        using var relay = WebSocket.CreateFromStream(
            server.GetStream(),
            true,
            null,
            Timeout.InfiniteTimeSpan);
        using var socket = WebSocket.CreateFromStream(
            client.GetStream(),
            false,
            null,
            Timeout.InfiniteTimeSpan);
        await Send(relay, /* language=JSON */ """{"type":"hello","clientId":"ab+c"}""");
        await using var controller = await PulseLinkSocket.AttachAsync(
            socket,
            new Uri("ws://localhost/v4?a=1"),
            new SocketOptions
            {
                ResponseTimeout = TimeSpan.FromMilliseconds(timeoutMs)
            });
        Assert.AreEqual("?a=1&tid=ab%2Bc", controller.GetPairingUri().Query);
        await Send(relay, /* language=JSON */ """{"type":"client_attached","clientId":"one"}""");
        await test(relay, controller).WaitAsync(TimeSpan.FromSeconds(8));
    }

    private static Task Message(WebSocket relay, string id, JObject data)
    {
        return Send(
            relay,
            new JObject
            {
                ["type"] = "message",
                ["clientId"] = id,
                ["data"] = data
            }.ToString());
    }

    private static Task Reply(
        WebSocket relay,
        string app,
        JToken request,
        JToken result)
    {
        return Message(
            relay,
            app,
            new JObject
            {
                ["t"] = "resp",
                ["reqId"] = request["reqId"],
                ["result"] = result
            });
    }

    [TestMethod]
    [DataRow("COYOTE_020", 3)]
    [DataRow("COYOTE_030", 8)]
    [DataRow("BMTR_1", 8)]
    public async Task PulseWireFormatsAndSlotReuse(string type, int width)
    {
        var token = TestContext.CancellationToken;
        await WithRelay(async (relay, controller) =>
        {
            var app = await controller.WaitForAppAsync(token);
            var slot = new JObject
            {
                ["slotId"] = "s",
                ["name"] = "demo",
                ["type"] = type
            };
            var fetch = app.GetDevicesAsync(token);
            await Reply(
                relay,
                "one",
                (await Read(relay))["data"]!,
                new JObject
                {
                    ["devices"] = new JArray(slot)
                });
            var device = (await fetch).Single();
            byte[] frame = [.. Enumerable.Range(0, width).Select(i => (byte)(255 - i))];
            foreach (var encoding in Enum.GetValues<PulseFrameEncoding>())
            {
                var options = new OperationOptions
                {
                    FrameEncoding = encoding
                };
                Assert.ThrowsExactly<ProtocolException>(() =>
                    device.AppendPulseAsync(
                        Channel.A,
                        [frame, new byte[width - 1]],
                        options,
                        token));
                var operation = await device.AppendPulseAsync(Channel.A, [frame], options, token);
                var request = (await Read(relay))["data"]!;
                Assert.AreEqual(operation.RequestId, (string?)request["reqId"]);
                var sent = request["data"]!["v"]![0]!;
                if (encoding == PulseFrameEncoding.Hexadecimal)
                    Assert.AreEqual(Convert.ToHexString(frame), (string?)sent);
                else
                    Assert.AreSequenceEqual(frame, [.. sent.Values<byte>()]);
                await Reply(
                    relay,
                    "one",
                    request,
                    JObject.Parse("""{"type":0,"reason":"completed"}"""));
                await operation.Completion;
            }

            await Message(
                relay,
                "one",
                JObject.Parse("""{"t":"ev","ev":"devices.patch","removed":["s"]}"""));
            await Message(
                relay,
                "one",
                new JObject
                {
                    ["t"] = "ev",
                    ["ev"] = "devices.patch",
                    ["added"] = new JArray(slot)
                });
            var ping = app.PingAsync(token);
            await Reply(relay, "one", (await Read(relay))["data"]!, new JObject());
            await ping;
            Assert.AreNotSame(device, app.GetDevice("s"));
            await Assert.ThrowsAsync<RemoteDeviceUnavailableException>(() =>
                device.ClearAsync(token: token));
        });
    }

    [TestMethod]
    public async Task LateResponseCannotCompleteANewRequestAndDisconnectFailsPendingCalls()
    {
        var token = TestContext.CancellationToken;
        await WithRelay(
            async (relay, controller) =>
            {
                var app = await controller.WaitForAppAsync(token);
                var expired = app.PingAsync(token);
                var old = (await Read(relay))["data"]!;
                await Assert.ThrowsAsync<TimeoutException>(() => expired);
                var current = app.PingAsync(token);
                await Read(relay);
                await Reply(relay, "one", old, new JObject());
                await Send(relay, """{"type":"client_disconnected","clientId":"one"}""");
                await Assert.ThrowsAsync<AppDisconnectedException>(() => current);
            },
            500);
    }

    [TestMethod]
    public async Task VersionedSnapshotsPreserveServerOrderingAndIsolateMutableProps()
    {
        var token = TestContext.CancellationToken;
        await WithRelay(async (relay, socket) =>
        {
            var app = await socket.WaitForAppAsync(token);
            Assert.AreSame(app, socket.FindApp("one"));
            var ping = app.PingTimestampAsync(token);
            await Reply(relay, "one", (await Read(relay))["data"]!, "1723145678901");
            Assert.AreEqual(1723145678901L, await ping);
            var fetch = app.GetDevicesAsync(token);
            await Reply(
                relay,
                "one",
                (await Read(relay))["data"]!,
                JObject.Parse(
                    """
                    {"devices":[
                      {"id":12,"slotId":"x","type":"COYOTE_030","name":"A","props":{"battery":80},
                       "slotState":{"channelA":{"comfortLimit":{"max":12}}}},
                      {"slotId":"y","type":"OVC_1","name":"B","props":{"pressure":-1.25}}
                    ]}
                    """));
            var device = (await fetch)[0];
            var original = (CoyoteSnapshot)device.Snapshot;
            Assert.AreEqual(12u, original.Id);
            Assert.AreEqual(DeviceKind.CoyoteV3, original.Kind);
            original.ComfortLimits.A!["max"] = 100;
            original.Props["battery"] = 0;
            Assert.AreEqual(12, (int)original.ComfortLimits.A!["max"]!);
            Assert.AreEqual(80, original.Battery!.Value);
            Assert.AreEqual(-1.25d, ((CivetSnapshot)app.GetSnapshot("y")!).Pressure);
            var invalid = app.GetDevicesAsync(token);
            await Reply(
                relay,
                "one",
                (await Read(relay))["data"]!,
                JObject.Parse("""{"devices":[{}]}"""));
            await Assert.ThrowsAsync<ProtocolException>(() => invalid);
            Assert.AreSame(original, app.GetSnapshot("x"));
            await using var updates =
                device.UpdatesAsync(token).GetAsyncEnumerator(TestContext.CancellationToken);
            var updated = updates.MoveNextAsync();
            await Message(
                relay,
                "one",
                JObject.Parse(
                    """
                    {"t":"ev","ev":"devices.snapshot","devices":[
                      {"slotId":"y","type":"OVC_1","name":"B"},
                      {"slotId":"x","type":"COYOTE_030","name":"A","props":{"battery":76}}
                    ]}
                    """));
            Assert.IsTrue(await updated);
            Assert.IsGreaterThan(original.Revision, updates.Current.Revision);
            Assert.AreEqual(76, updates.Current.Battery!.Value);
            Assert.AreEqual("y", app.Snapshots[0].SlotId);
            var removed = updates.MoveNextAsync();
            await Message(
                relay,
                "one",
                JObject.Parse(
                    """
                    {"t":"ev","ev":"devices.patch","removed":["x"]}
                    """));
            Assert.IsFalse(await removed);
            Assert.IsNull(app.GetSnapshot("x"));
        });
    }

    [TestMethod]
    public async Task TypedPulseOperationsUseTheLocalWireCodecs()
    {
        var token = TestContext.CancellationToken;
        await WithRelay(async (relay, socket) =>
        {
            var app = await socket.WaitForAppAsync(token);
            var fetch = app.GetDevicesAsync(token);
            await Reply(
                relay,
                "one",
                (await Read(relay))["data"]!,
                JObject.Parse(
                    """
                    {"devices":[{"slotId":"2","type":"COYOTE_020","name":"V2"},
                                {"slotId":"3","type":"COYOTE_030","name":"V3"}]}
                    """));
            var devices = await fetch;
            Assert.ThrowsExactly<NotSupportedException>(() =>
                devices[1].AppendPwmAsync(Channel.A, [default], token: token));
            var pwm = await devices[0]
                .AppendPwmAsync(Channel.A, [new PwmPulse(1, 10, 3)], token: token);
            var first = (await Read(relay))["data"]!;
            Assert.AreEqual("418101", (string?)first["data"]!["v"]![0]);
            var wave = WaveformFrame.Repeat(
                new PulseSample(PulseInterval.FromHz(10), new PulseAmplitude(5)));
            var pulse =
                await devices[1].AppendWaveformsAsync(Channel.B, [wave, default], token: token);
            var second = (await Read(relay))["data"]!;
            Assert.AreEqual("6464646405050505", (string?)second["data"]!["v"]![0]);
            Assert.AreEqual("0000000000000065", (string?)second["data"]!["v"]![1]);
            foreach (var request in new[]
                     {
                         second,
                         first
                     })
                await Reply(
                    relay,
                    "one",
                    request,
                    JObject.Parse("""{"type":0,"reason":"completed"}"""));
            await Task.WhenAll(pwm.Completion, pulse.Completion);
        });
    }

    [TestMethod]
    public async Task PatchesAndCompletionAreRoutedBySlotAndRequest()
    {
        await WithRelay(async (relay, controller) =>
        {
            var app = await controller.WaitForAppAsync(TestContext.CancellationToken);
            var fetch = app.GetDevicesAsync(TestContext.CancellationToken);
            var request = await Read(relay);
            await Reply(
                relay,
                "one",
                request["data"]!,
                JObject.Parse(
                    """
                    {
                      "devices": [
                        {
                          "slotId": "s",
                          "name": "设备",
                          "type": "COYOTE_030",
                          "props": {
                            "power": 80,
                            "extra": {
                              "x": 1
                            }
                          }
                        }
                      ]
                    }
                    """));
            var device = (await fetch).Single();
            var before = device.Snapshot;
            await Message(
                relay,
                "one",
                JObject.Parse(
                    """
                    {"t":"ev","ev":"slots.patch","slots":[{"slotId":"s","props":{"power":75,"extra":{"y":2}}}]}
                    """));
            var operation = await device.AppendPulseAsync(
                Channel.B,
                [new byte[8]],
                token: TestContext.CancellationToken);
            var op = (await Read(relay))["data"]!;
            Assert.AreEqual(3, (int)op["data"]!["ver"]!);
            Assert.AreEqual("0000000000000000", (string?)op["data"]!["v"]![0]);
            Assert.IsFalse(operation.Completion.IsCompleted);
            var clear = device.ClearAsync(Channel.B, TestContext.CancellationToken);
            var clearRequest = await Read(relay);
            await Reply(relay, "one", clearRequest["data"]!, new JObject());
            await clear;
            Assert.IsFalse(operation.Completion.IsCompleted);
            await Reply(
                relay,
                "one",
                op,
                JObject.Parse("""{"type":0,"reason":"cleared","slotId":"s","channel":1}"""));
            Assert.AreEqual(OperationEndReason.Cleared, (await operation.Completion).Reason);
            Assert.AreEqual<byte?>(80, before.Battery);
            Assert.AreEqual<byte?>(75, device.Snapshot.Battery);
            Assert.AreEqual(2, ((JObject)device.Snapshot.Raw["props"]!["extra"]!).Count);
            await Message(
                relay,
                "one",
                JObject.Parse("""{"t":"ev","ev":"devices.patch","removed":["s"]}"""));
            var ping = app.PingAsync(TestContext.CancellationToken);
            await Reply(relay, "one", (await Read(relay))["data"]!, 42);
            await ping;
            await Assert.ThrowsAsync<RemoteDeviceUnavailableException>(() =>
                device.ResetIntensityAsync(Channel.A, TestContext.CancellationToken));
        });
    }

    [TestMethod]
    public async Task CrossAppReplyCannotCompletePendingCall()
    {
        await WithRelay(
            async (relay, controller) =>
            {
                var one = await controller.WaitForAppAsync(TestContext.CancellationToken);
                await Send(relay, """{"type":"client_attached","clientId":"two"}""");
                var call = one.PingAsync(TestContext.CancellationToken);
                var request = (await Read(relay))["data"]!;
                await Reply(relay, "two", request, 987);
                await Send(relay, """{"type":"client_disconnected","clientId":"one"}""");
                await Assert.ThrowsAsync<AppDisconnectedException>(() => call);
                var two = controller.Apps.Single();
                Assert.AreEqual("two", two.ClientId);
                using var cancel = new CancellationTokenSource();
                var cancelled = two.PingAsync(cancel.Token);
                await Read(relay);
                await cancel.CancelAsync();
                await Assert.ThrowsAsync<OperationCanceledException>(() => cancelled);
                await Assert.ThrowsAsync<TimeoutException>(() =>
                    two.PingAsync(TestContext.CancellationToken));
            },
            300);
    }

    [TestMethod]
    public void InvalidEnvelopesAndFrameWidthsAreRejected()
    {
        Assert.ThrowsExactly<ProtocolException>(() =>
            V4.Rpc(JObject.Parse("""{"t":"resp","reqId":"r","result":{},"error":"x"}""")));
        Assert.ThrowsExactly<ProtocolException>(() =>
            V4.Operation(JObject.Parse("""{"s":"s","c":0,"t":0,"v":["010203"]}""")));
        Assert.ThrowsExactly<ProtocolException>(() =>
            V4.Operation(JObject.Parse("""{"s":"s","c":0,"t":0,"ver":2,"v":[[1,2,300]]}""")));
        Assert.ThrowsExactly<ProtocolException>(() => V4.Parse("""{"t":"req","t":"ev"}"""));
    }

    [TestMethod]
    public async Task RustRelayRoundTrip()
    {
        var binary = Environment.GetEnvironmentVariable("PULSELINK_RELAY_BIN");
        if (string.IsNullOrEmpty(binary))
            Assert.Inconclusive("Set PULSELINK_RELAY_BIN to run the repository relay.");
        using var relay = Process.Start(
            new ProcessStartInfo(binary, "--bind 127.0.0.1:0")
            {
                RedirectStandardOutput = true,
                UseShellExecute = false
            })!;
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        try
        {
            var line = await relay.StandardOutput.ReadLineAsync(deadline.Token);
            var address = new Uri(line!["controller: ".Length..]);
            await using var controller =
                await PulseLinkSocket.ConnectAsync(address, deadline.Token);
            using var app = new ClientWebSocket();
            await app.ConnectAsync(controller.GetPairingUri(), deadline.Token);
            var peer = await controller.WaitForAppAsync(deadline.Token);
            var ping = peer.PingAsync(deadline.Token);
            JObject message;
            do
            {
                message = await Read(app);
            }
            while ((string?)message["type"] != "message");

            Assert.AreEqual("ping", (string?)message["data"]!["m"]);
            await Send(
                app,
                new JObject
                {
                    ["type"] = "message",
                    ["data"] = new JObject
                    {
                        ["t"] = "resp",
                        ["reqId"] = message["data"]!["reqId"],
                        ["result"] = 123
                    }
                }.ToString());
            await ping;
        }
        finally
        {
            if (!relay.HasExited) relay.Kill();
            await relay.WaitForExitAsync(TestContext.CancellationToken);
        }
    }
}