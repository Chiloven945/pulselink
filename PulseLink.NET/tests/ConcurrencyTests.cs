using PulseLink.Protocol;
using PulseLink.Protocol.Coyote.V2;
using PulseLink.Testing;

namespace PulseLink.Tests;

[TestClass]
public class ConcurrencyTests
{
    private static readonly CoyoteV3Options Options = new()
    {
        Safety = new SafetyPolicy(new ChannelPair<Intensity>(new Intensity(10), new Intensity(10))),
        Settings = new BfCommand(new ChannelPair<Intensity>(new Intensity(10), new Intensity(10)))
    };

    public TestContext TestContext { get; set; }

    [TestMethod]
    public async Task ResponseDuringBlockedFrameCannotAcknowledgeNextRequest()
    {
        var central = new MockBluetooth();
        await using var session = await CoyoteV3Session.ConnectAsync(
            central,
            new DeviceId("device"),
            Options,
            token: TestContext.CancellationToken);

        var link = central.Latest!;
        link.AutoAck = false;

        var frame = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var written = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        link.OnWrite = (bytes, token) =>
        {
            if (bytes[1] >> 4 == 0) return frame.Task.WaitAsync(token);
            written.TrySetResult();
            return Task.CompletedTask;
        };

        var playing = session.PlayAsync(
            new PatternBuilder().Append(default, default, 3).Build(),
            token: TestContext.CancellationToken);
        var request = session.SetIntensityAsync(
            Channel.A,
            new Intensity(4),
            TestContext.CancellationToken);

        link.Notify(0xB1, 1, 0, 0);
        Assert.IsNull(session.State.PendingSequence);
        frame.SetResult();
        await written.Task.WaitAsync(TimeSpan.FromSeconds(2), TestContext.CancellationToken);
        Assert.IsFalse(request.IsCompleted);
        link.Notify(0xB1, 1, 4, 0);
        Assert.AreEqual(4, (await request).A.Value);
        link.AutoAck = true;
        await session.StopAsync(TestContext.CancellationToken);
        await Assert.ThrowsAsync<OperationCanceledException>(() => playing);
        Assert.AreEqual(15, link.Writes.Last().Data[1] & 15);
    }

    [TestMethod]
    public async Task NonzeroStopResponseIsVisibleToCaller()
    {
        var central = new MockBluetooth();
        await using var session =
            await CoyoteV3Session.ConnectAsync(
                central,
                new DeviceId("device"),
                token: TestContext.CancellationToken);

        central.Latest!.AutoAck = false;
        var stop = session.StopAsync(TestContext.CancellationToken);
        central.Latest.Notify(0xB1, 1, 1, 0);
        await Assert.ThrowsAsync<PulseLinkException>(() => stop);
        Assert.AreEqual(1, session.State.Actual!.Value.A.Value);
        central.Latest.AutoAck = true;
    }

    [TestMethod]
    public async Task V2NotificationsAndShutdownUseSeparateCharacteristics()
    {
        var link = new MockGattConnection();
        var session = (CoyoteV2Session)await DeviceSession.ConnectAsync(
            link,
            DeviceKind.CoyoteV2,
            TestContext.CancellationToken);
        await using var events = session
            .IntensityChanges.ReadAsync(TestContext.CancellationToken)
            .GetAsyncEnumerator(TestContext.CancellationToken);

        var next = events.MoveNextAsync();
        link.NotifyAt(new GattAddress(0x180B, 0x1504), 0xFF, 7, 0);
        Assert.IsTrue(await next);
        Assert.AreEqual(2047, events.Current.B.Value);
        await session.PulseAsync(Channel.B, new PwmPulse(1, 9, 0), TestContext.CancellationToken);
        await session.DisposeAsync();
        Assert.AreEqual(new GattAddress(0x180B, 0x1506), link.Writes.First().Address);
        Assert.AreEqual(new GattAddress(0x180B, 0x1504), link.Writes.ElementAt(1).Address);
        Assert.IsTrue(link.Writes.Skip(1).All(write => write.Data.All(b => b == 0)));
    }

    [TestMethod]
    public async Task CivetStopsReportingOnShutdown()
    {
        var link = new MockGattConnection();
        var session = (CivetSession)await DeviceSession.ConnectAsync(
            link,
            DeviceKind.Civet,
            TestContext.CancellationToken);
        await session.ReportAsync(true, token: TestContext.CancellationToken);
        await session.DisposeAsync();

        Assert.AreEqual(0xD0, link.Writes.First().Data[2]);
        Assert.AreEqual(0, link.Writes.Last().Data[2]);
        Assert.ThrowsExactly<ArgumentOutOfRangeException>(() => CivetCodec.Configure(false, 2));
    }

    [TestMethod]
    public async Task ActiveFramesRequireKnownIntensityAndExplicitLimits()
    {
        var central = new MockBluetooth();
        await using var session =
            await CoyoteV3Session.ConnectAsync(
                central,
                new DeviceId("device"),
                token: TestContext.CancellationToken);
        var frame = WaveformFrame.Repeat(
            new PulseSample(
                new PulseInterval(100),
                new PulseAmplitude(5)));
        var pattern = new PatternBuilder().Append(frame, default).Build();

        await session.StopAsync(TestContext.CancellationToken);
        await Assert.ThrowsAsync<SafetyLimitException>(() =>
            session.PlayAsync(pattern, token: TestContext.CancellationToken));
        Assert.IsTrue(
            central.Latest!
                .Writes
                .Where(w => w.Data[0] == 0xB0)
                .All(w => w.Data[11] == 101));
    }
}