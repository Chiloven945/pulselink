using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text;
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