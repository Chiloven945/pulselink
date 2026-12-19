using PulseLink.Protocol;
using PulseLink.Protocol.Coyote.V2;
using PulseLink.Testing;

namespace PulseLink.Tests;

[TestClass]
public sealed class SessionTests
{
    private readonly MockGattConnection _link = new();

    private readonly CoyoteV3Options _options = new()
    {
        Safety = new SafetyPolicy(new ChannelPair<Intensity>(new Intensity(25), new Intensity(10))),
        Settings = new BfCommand(new ChannelPair<Intensity>(new Intensity(20), new Intensity(15)))
    };

    public TestContext TestContext { get; set; }

    private Task<CoyoteV3Session> Open(IPlaybackClock? clock = null)
    {
        return CoyoteV3Session.ConnectAsync(
            new MockBluetooth
            {
                Create = () => _link
            },
            new DeviceId("test"),
            _options,
            clock,
            TestContext.CancellationToken);
    }

    [TestMethod]
    public async Task AckUsesReportedValueAndRejectsUnrelatedFeedback()
    {
        await using var session = await Open();
        Assert.AreEqual(80, session.State.Battery!.Value.Value);
        Assert.IsTrue(_link.Writes.First().WithResponse);
        Assert.AreEqual(0xBF, _link.Writes.First().Data[0]);

        _link.AutoAck = false;
        var request = session.SetIntensityAsync(
            Channel.A,
            new Intensity(15),
            TestContext.CancellationToken);
        _link.Notify(0xB1, 0, 2, 0);
        Assert.AreEqual(2, session.State.Actual!.Value.A.Value);

        var mismatch =
            new TaskCompletionSource<CoyoteV3Event>(
                TaskCreationOptions.RunContinuationsAsynchronously);
        session.SessionEvent += e => mismatch.TrySetResult(e);
        _link.Notify(0xB1, 4, 4, 0);
        Assert.AreEqual(
            new CoyoteV3Event.SequenceMismatch(1, 4),
            await mismatch.Task.WaitAsync(TimeSpan.FromSeconds(2), TestContext.CancellationToken));
        Assert.AreEqual(4, session.State.LastResponse!.Value.Sequence);
        Assert.AreEqual(4, session.State.Actual!.Value.A.Value);
        Assert.IsFalse(request.IsCompleted);

        _link.Notify(0xB1, 1, 9, 0);
        Assert.AreEqual(9, (await request).A.Value);

        _link.AutoAck = true;
    }

    [TestMethod]
    public async Task StopPreemptsQueueAndClearsBothChannels()
    {
        await using var session = await Open();
        _link.AutoAck = false;
        var first = session.SetIntensityAsync(
            Channel.A,
            new Intensity(2),
            TestContext.CancellationToken);
        var second = session.SetIntensityAsync(
            Channel.B,
            new Intensity(3),
            TestContext.CancellationToken);

        _link.AutoAck = true;
        await session.StopAsync(TestContext.CancellationToken);
        await Assert.ThrowsAsync<OperationCanceledException>(() => first);
        await Assert.ThrowsAsync<OperationCanceledException>(() => second);
        Assert.HasCount(3, _link.Writes);
        Assert.AreEqual(
            "B02F000000000000000000650000000000000065",
            Convert.ToHexString(_link.Writes.Last().Data));
    }

    [TestMethod]
    public async Task SafetyAndAckTimeoutPreventBlindIncreases()
    {
        await using var session = await CoyoteV3Session.ConnectAsync(
            new MockBluetooth
            {
                Create = () => _link
            },
            new DeviceId("id"),
            _options with
            {
                AckTimeout = TimeSpan.FromMilliseconds(35)
            },
            token: TestContext.CancellationToken);
        await Assert.ThrowsAsync<SafetyLimitException>(() =>
            session.SetIntensityAsync(Channel.A, new Intensity(21), TestContext.CancellationToken));
        await Assert.ThrowsAsync<SafetyLimitException>(() =>
            session.SetIntensityAsync(Channel.B, new Intensity(11), TestContext.CancellationToken));
        await Assert.ThrowsAsync<SafetyLimitException>(() =>
            session.AdjustIntensityAsync(
                Channel.A,
                new IntensityDelta(1),
                TestContext.CancellationToken));
        _link.Notify(0xB1, 0, 5, 0);
        _link.AutoAck = false;
        await using var events = session
            .SessionEventsAsync(TestContext.CancellationToken)
            .GetAsyncEnumerator(TestContext.CancellationToken);
        var timeout = events.MoveNextAsync();
        await Assert.ThrowsAsync<IntensityAckTimeoutException>(() =>
            session.AdjustIntensityAsync(
                Channel.A,
                new IntensityDelta(2),
                TestContext.CancellationToken));
        Assert.IsTrue(await timeout);
        Assert.AreEqual(new CoyoteV3Event.AckTimeout(1), events.Current);
        Assert.IsNull(session.State.Actual);
        Assert.HasCount(2, _link.Writes);
        _link.AutoAck = true;
    }

    [TestMethod]
    public async Task InitializationFailureReleasesGatt()
    {
        _link.Capabilities = _ => GattProperties.Write;
        await Assert.ThrowsAsync<TransportException>(() => Open());
        Assert.IsTrue(_link.Disposed);
        Assert.IsEmpty(_link.Writes);
    }

    [TestMethod]
    public async Task WrapAndDispose()
    {
        _link.Capabilities = _ =>
            GattProperties.WriteWithoutResponse | GattProperties.Notify | GattProperties.Read;
        var session = await Open();
        for (var i = 0; i < 16; i++)
            await session.SetIntensityAsync(Channel.B, default, TestContext.CancellationToken);
        Assert.IsFalse(_link.Writes.Last().WithResponse);
        Assert.AreEqual(1, _link.Writes.Last().Data[1] >> 4);
        await session.DisposeAsync();
        await session.DisposeAsync();
        Assert.IsTrue(_link.Disposed);
        Assert.HasCount(18, _link.Writes);
    }

    [TestMethod]
    public async Task ConcurrentSettingsUpdatesAndManualRecoveryPreserveOnlyTheLatestSettings()
    {
        var token = TestContext.CancellationToken;
        var central = new MockBluetooth();
        await using var session = await CoyoteV3Session.ConnectAsync(
            central,
            new DeviceId("manual"),
            _options,
            token: token);
        var old = central.Latest!;
        var unblock = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        old.OnWrite = (_, t) => unblock.Task.WaitAsync(t);
        var changeA = session.SetSoftLimitAsync(Channel.A, new Intensity(8), token);
        var balance = session.SetBalanceAsync(
            new ChannelPair<byte>(3, 4),
            new ChannelPair<byte>(5, 6),
            token);
        var changeB = session.SetSoftLimitAsync(Channel.B, new Intensity(7), token);
        unblock.SetResult();
        await Task.WhenAll(changeA, balance, changeB);
        var expected = new byte[]
        {
            0xBF,
            8,
            7,
            3,
            4,
            5,
            6
        };
        Assert.AreSequenceEqual(expected, old.Writes.Last().Data);
        await session.SetIntensityAsync(Channel.A, new Intensity(5), token);
        var attempts = 0;
        var ready = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        central.Create = () =>
        {
            Interlocked.Increment(ref attempts);
            return new MockGattConnection
            {
                OnWrite = (_, t) => ready.Task.WaitAsync(t)
            };
        };
        old.Drop();
        var first = session.ReconnectAsync(token);
        var second = session.ReconnectAsync(token);
        ready.SetResult();
        await Task.WhenAll(first, second);
        await session.ReconnectAsync(token);
        Assert.AreEqual(1, attempts);
        Assert.IsTrue(old.Disposed);
        Assert.AreSequenceEqual(expected, central.Latest!.Writes.Single().Data);
        Assert.IsNull(session.State.Actual);
        Assert.IsNull(session.State.LastResponse);
        Assert.AreEqual(ConnectionState.Ready, session.Connection);
    }

    [TestMethod]
    public async Task FailedManualRecoveryCanBeRetriedWithoutRecreatingTheSession()
    {
        var token = TestContext.CancellationToken;
        var central = new MockBluetooth();
        await using var session = await CoyoteV3Session.ConnectAsync(
            central,
            new DeviceId("retry"),
            token: token);
        central.Create = () => throw new IOException("Unavailable");
        central.Latest!.Drop();
        await Assert.ThrowsAsync<TransportException>(() => session.ReconnectAsync(token));
        Assert.AreEqual(ConnectionState.Disconnected, session.Connection);
        central.Create = () => new MockGattConnection();
        await session.ReconnectAsync(token);
        Assert.AreEqual(ConnectionState.Ready, session.Connection);
    }

    [TestMethod]
    public async Task ReconnectionInitializesWithoutReplaying()
    {
        var central = new MockBluetooth();
        await using var session = await CoyoteV3Session.ConnectAsync(
            central,
            new DeviceId("test"),
            _options with
            {
                Reconnect = new ReconnectOptions(1, 1)
            },
            token: TestContext.CancellationToken);
        await session.SetIntensityAsync(Channel.A, new Intensity(5), TestContext.CancellationToken);
        var original = central.Latest!;
        var ready =
            new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);

        session.StateChanged += state =>
        {
            if (state.Connection == ConnectionState.Ready && original.Disposed)
                ready.TrySetResult(true);
        };
        original.Drop();
        await ready.Task.WaitAsync(TimeSpan.FromSeconds(3), TestContext.CancellationToken);
        Assert.AreNotSame(original, central.Latest);
        Assert.AreEqual(0xBF, central.Latest!.Writes.Single().Data[0]);
        Assert.IsNull(session.State.Actual);
    }

    [TestMethod]
    public async Task MissedTicksSkipFramesWhileAckIsPending()
    {
        await using var session = await Open(new ScriptedClock(210, 300));
        _link.Notify(0xB1, 0, 0, 0);
        _link.AutoAck = false;
        var request = session.SetIntensityAsync(
            Channel.A,
            new Intensity(1),
            TestContext.CancellationToken);
        var builder = new PatternBuilder();
        for (var i = 1; i <= 3; i++)
            builder.Append(
                WaveformFrame.Repeat(new PulseSample(new PulseInterval(10), new PulseAmplitude(i))),
                default);

        await session.PlayAsync(builder.Build(), token: TestContext.CancellationToken);
        Assert.AreSequenceEqual(
            new byte[]
            {
                1,
                3,
                0
            },
            [.. _link.Writes.Skip(2).Select(w => w.Data[8])]);
        Assert.IsFalse(request.IsCompleted);
        _link.Notify(0xB1, 1, 1, 0);
        await request;
        _link.AutoAck = true;
    }

    [TestMethod]
    public async Task LagStopsAndSilences()
    {
        await using var session = await Open(new ScriptedClock(650));
        await Assert.ThrowsAsync<TimeoutException>(() =>
            session.PlayAsync(
                new PatternBuilder().Append(default, default, 10).Build(),
                token: TestContext.CancellationToken));
        Assert.IsFalse(session.State.Playing);
        Assert.AreEqual(101, _link.Writes.Last().Data[19]);
    }

    [TestMethod]
    public async Task PrivacyFallbackExcludesNamedAccessories()
    {
        var central = new MockBluetooth(
            new Advertisement(
                new DeviceId("one"),
                null,
                [DeviceProfiles.CoyoteV3.Service]),
            new Advertisement(
                new DeviceId("two"),
                DeviceProfiles.Civet.Name,
                [DeviceProfiles.Civet.Service]));
        await using var client = new PulseLinkClient(central);
        var result = await client.ScanAsync(
            DeviceProfiles.CoyoteV3,
            TimeSpan.FromSeconds(1),
            TestContext.CancellationToken);
        Assert.IsTrue(result.Single().IsCandidate);
        Assert.AreEqual("one", result[0].Id.Value);
        Assert.HasCount(2, central.Scans);
    }

    [TestMethod]
    public async Task AccessoryInitializationAndShutdown()
    {
        var paw = (PawPrintsSession)await DeviceSession.ConnectAsync(
            _link,
            DeviceKind.PawPrints11,
            TestContext.CancellationToken);
        Assert.AreSequenceEqual(TriggerConfiguration.None().Encode(), _link.Writes.Single().Data);
        _link.Notify(0x51, 0, 1, 30);
        Assert.AreEqual(30, paw.Battery!.Value.Value);
        await paw.DisposeAsync();
        var other = new MockGattConnection();
        var opossum = (OpossumSession)await DeviceSession.ConnectAsync(
            other,
            DeviceKind.Opossum,
            TestContext.CancellationToken);
        Assert.ThrowsExactly<TransportException>(() =>
            opossum.SyncDisplayAsync(default, default, TestContext.CancellationToken));
        other.NegotiatedMtu = 24;
        await opossum.SyncDisplayAsync(default, default, TestContext.CancellationToken);
        await opossum.DisposeAsync();
        Assert.HasCount(24, other.Writes.First().Data);
        Assert.AreSequenceEqual(
            new byte[]
            {
                0xB3,
                0,
                0
            },
            other.Writes.Last().Data);
    }

    [TestMethod]
    public void PackedDataPreservesSignedSamplesAndChannelOrder()
    {
        var data = new byte[17];
        data[0] = 0xD0;
        data[8] = 0xFE;
        data[9] = 0xFF;
        Assert.AreEqual(-0.02m, CivetCodec.Decode(data).Pressure.Kpa);
        var pwm = PwmCodec.Decode([0xFF, 0x0F, 0x00]);
        Assert.AreEqual(1, pwm.A.Value);
        Assert.AreEqual(2047, pwm.B.Value);
        Assert.AreEqual(new PwmPulse(31, 1023, 31), PwmPulse.Decode([255, 255, 15]));
        var sensor =
            (PawPrintsMessage.Sensor)PawPrintsMessage.Decode([0xD0, 0, 1, 0, 0, 0xFF, 1, 2, 3]);
        Assert.AreEqual(-1, sensor.X);
    }

    private sealed class ScriptedClock(params int[] elapsedMs) : IPlaybackClock
    {
        private int _index;
        public TimeSpan Elapsed { get; private set; }

        public Task DelayAsync(TimeSpan delay, CancellationToken token)
        {
            Elapsed = TimeSpan.FromMilliseconds(elapsedMs[_index++]);
            return Task.CompletedTask;
        }
    }
}