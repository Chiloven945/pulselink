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
    public async Task BatteryRefreshCannotOverwriteANewerNotificationOrBlockStop()
    {
        var token = TestContext.CancellationToken;
        var central = new MockBluetooth();
        await using var session = await CoyoteV3Session.ConnectAsync(
            central,
            new DeviceId("battery"),
            token: token);
        var link = central.Latest!;
        var response =
            new TaskCompletionSource<byte[]>(TaskCreationOptions.RunContinuationsAsynchronously);
        link.OnRead = (_, t) => response.Task.WaitAsync(t);
        var refresh = session.RefreshBatteryAsync(token);
        link.NotifyAt(new GattAddress(0x180A, 0x1500), 77);
        response.SetResult([78]);
        Assert.AreEqual(77, (await refresh).Value);
        Assert.AreEqual(77, session.State.Battery!.Value.Value);
        link.OnRead = (_, t) => new TaskCompletionSource<byte[]>().Task.WaitAsync(t);
        var blocked = session.RefreshBatteryAsync(token);
        await session.StopAsync(token);
        await Assert.ThrowsAsync<OperationCanceledException>(() => blocked);
        Assert.AreEqual(15, link.Writes.Last().Data[1] & 15);
    }

    [TestMethod]
    public async Task V2ChannelWritesUseLatestFeedbackEvenIfItArrivedDuringAWrite()
    {
        var token = TestContext.CancellationToken;
        var link = new MockGattConnection();
        await using var session = (CoyoteV2Session)await DeviceSession.ConnectAsync(
            link,
            DeviceKind.CoyoteV2,
            token);
        var characteristic = new GattAddress(0x180B, 0x1504);
        var unblock = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        link.OnWrite = (_, t) => unblock.Task.WaitAsync(t);
        var first = session.SetChannelIntensityAsync(Channel.A, new CoyoteV2Intensity(5), token);
        var second = session.SetChannelIntensityAsync(Channel.B, new CoyoteV2Intensity(9), token);
        link.NotifyAt(
            characteristic,
            PwmCodec.Encode(
                new ChannelPair<CoyoteV2Intensity>(
                    new CoyoteV2Intensity(7),
                    new CoyoteV2Intensity(6))));
        unblock.SetResult();
        await Task.WhenAll(first, second);
        Assert.AreEqual(
            new ChannelPair<CoyoteV2Intensity>(new CoyoteV2Intensity(5), default),
            PwmCodec.Decode(link.Writes.First().Data));
        Assert.AreEqual(
            new ChannelPair<CoyoteV2Intensity>(new CoyoteV2Intensity(7), new CoyoteV2Intensity(9)),
            PwmCodec.Decode(link.Writes.Last().Data));
        await session.StopAsync(token);
        await session.SetChannelIntensityAsync(Channel.B, new CoyoteV2Intensity(1), token);
        Assert.AreEqual(default, PwmCodec.Decode(link.Writes.Last().Data).A);
    }

    [TestMethod]
    public async Task OpossumPreservesVibrationUntilStoppedAndKeepsButtonFeedbackSeparate()
    {
        var token = TestContext.CancellationToken;
        var link = new MockGattConnection();
        await using var session =
            (OpossumSession)await DeviceSession.ConnectAsync(link, DeviceKind.Opossum, token);
        await session.SetChannelIntensityAsync(Channel.B, new Intensity(3), token);
        Assert.AreSequenceEqual(
            new byte[]
            {
                0xB3,
                0xFF,
                3
            },
            link.Writes.Last().Data);
        var a = new Vibration(
            new PulseAmplitude(5),
            new PulseAmplitude(6),
            new PulseAmplitude(7),
            new PulseAmplitude(8));
        var b = new Vibration(
            new PulseAmplitude(1),
            new PulseAmplitude(2),
            new PulseAmplitude(3),
            new PulseAmplitude(4));
        await session.VibrateChannelAsync(Channel.A, a, token);
        await session.VibrateChannelAsync(Channel.B, b, token);
        Assert.AreSequenceEqual(OpossumCodec.Vibrate(a, b), link.Writes.Last().Data);
        link.Notify(0xB3, 7, 9);
        link.Notify(Convert.FromHexString("D0070201000000000000000000000000"));
        Assert.AreEqual(9, session.ReportedIntensity!.Value.B.Value);
        Assert.AreEqual(258, session.LatestButtons!.Value.Buttons);
        await session.StopAsync(token);
        await session.VibrateChannelAsync(Channel.B, b, token);
        Assert.AreSequenceEqual(OpossumCodec.Vibrate(default, b), link.Writes.Last().Data);
    }

    [TestMethod]
    public async Task SensorSnapshotsSurviveMalformedPacketsAndBatteryRefresh()
    {
        var token = TestContext.CancellationToken;
        var paw = new MockGattConnection();
        await using var session =
            (PawPrintsSession)await DeviceSession.ConnectAsync(paw, DeviceKind.PawPrints11, token);
        paw.Notify(0x51, 1, 2, 70);
        paw.Notify(0x5A, 3, 4, 5);
        var snapshot = session.Snapshot;
        paw.Notify(0xD0, 0, 1, 0, 0, 0xFF, 1, 2, 3);
        paw.Notify(0xD0, 0);
        Assert.IsNull(snapshot.Sensor);
        Assert.AreEqual(-1, session.Snapshot.Sensor!.X);
        Assert.AreEqual(4, session.Snapshot.LastActivation!.EventId);
        Assert.AreEqual(70, session.Battery!.Value.Value);
        Assert.AreEqual(80, (await session.RefreshBatteryAsync(token)).Value);
        Assert.AreEqual(80, session.Battery!.Value.Value);
        var civet = new MockGattConnection();
        await using var pressure =
            (CivetSession)await DeviceSession.ConnectAsync(civet, DeviceKind.Civet, token);
        civet.Notify(Convert.FromHexString("D000000000000000FEFF00000000000000"));
        civet.Notify(0xD0);
        Assert.AreEqual(-0.02m, pressure.LatestReport!.Value.Pressure.Kpa);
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