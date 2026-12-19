using System.Threading.Channels;
using PulseLink.Testing;

namespace PulseLink.Tests;

[TestClass]
public sealed class PlaybackTests
{
    private readonly MockBluetooth _central = new();
    private readonly ManualClock _clock = new();
    private MockGattConnection Link => _central.Latest!;
    public TestContext TestContext { get; set; }

    private async Task<CoyoteV3Session> Open()
    {
        var limits = new ChannelPair<Intensity>(new Intensity(10), default);
        var session = await CoyoteV3Session.ConnectAsync(
            _central,
            new DeviceId("test"),
            new CoyoteV3Options
            {
                Safety = new SafetyPolicy(limits),
                Settings = new BfCommand(limits)
            },
            _clock,
            TestContext.CancellationToken);
        Link.Notify(0xB1, 0, 0, 0);
        return session;
    }

    private static Pattern PatternOf(params int[] amplitudes)
    {
        var builder = new PatternBuilder();
        foreach (var amplitude in amplitudes)
            builder.Append(
                WaveformFrame.Repeat(
                    new PulseSample(
                        new PulseInterval(10),
                        new PulseAmplitude(amplitude))),
                default);
        return builder.Build();
    }

    [TestMethod]
    public async Task PauseWaitsForWriteAndResumesAtNextLoopWithoutClockDrift()
    {
        await using var session = await Open();
        var write = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        Link.OnWrite = (bytes, token) =>
        {
            if (bytes[8] != 2) return Task.CompletedTask;
            entered.TrySetResult();
            return write.Task.WaitAsync(token);
        };
        var playback = session.StartPlayback(PatternOf(1, 2), 2, TestContext.CancellationToken);
        await _clock.AdvanceAsync(100);
        await entered.Task.WaitAsync(TimeSpan.FromSeconds(2), TestContext.CancellationToken);
        var pause = playback.PauseAsync();
        Assert.IsFalse(pause.IsCompleted);
        Assert.ThrowsExactly<InvalidOperationException>(playback.Resume);
        write.SetResult();
        await pause.WaitAsync(TimeSpan.FromSeconds(2), TestContext.CancellationToken);
        Assert.AreEqual(new PlaybackPosition(1, 0, true), playback.Position);
        Assert.IsFalse(session.State.Playing);
        Assert.IsFalse(playback.Completion.IsCompleted);
        _clock.Elapsed += TimeSpan.FromHours(1);
        playback.Resume();
        await _clock.AdvanceAsync(100);
        await _clock.AdvanceAsync(100);
        await playback.Completion.WaitAsync(TimeSpan.FromSeconds(2), TestContext.CancellationToken);
        Assert.AreEqual(PlaybackEndReason.Completed, playback.EndReason);
        Assert.AreEqual(new PlaybackPosition(2, 0, false), playback.Position);
        Assert.AreSequenceEqual(
            new byte[]
            {
                1,
                2,
                0,
                1,
                2,
                0
            },
            [.. Link.Writes.Skip(1).Select(w => w.Data[8])]);
        Assert.ThrowsExactly<InvalidOperationException>(playback.Resume);
    }

    [TestMethod]
    public async Task StopPreemptsResumeWhileWriterIsBusy()
    {
        await using var session = await Open();
        var token = TestContext.CancellationToken;
        var playback = session.StartPlayback(PatternOf(1, 2), token: token);
        await playback.PauseAsync();
        var unblock = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        Link.OnWrite = (bytes, ct) =>
            bytes[0] == 0xBF ? unblock.Task.WaitAsync(ct) : Task.CompletedTask;
        var configure = session.ConfigureAsync(session.State.AppliedSettings!, token);
        Assert.IsFalse(configure.IsCompleted);
        playback.Resume();
        var stop = session.StopAsync(token);
        unblock.SetResult();
        await Task.WhenAll(configure, stop);
        await Assert.ThrowsAsync<OperationCanceledException>(() => playback.Completion);
        Assert.ThrowsExactly<InvalidOperationException>(playback.Resume);
        Assert.AreSequenceEqual(
            new byte[]
            {
                1,
                0,
                0
            },
            [.. Link.Writes.Where(w => w.Data[0] == 0xB0).Select(w => w.Data[8])]);
        Assert.AreEqual(15, Link.Writes.Last().Data[1] & 15);
    }

    [TestMethod]
    public async Task ResumeRechecksSafetyAndStopInvalidatesPausedHandle()
    {
        await using var session = await Open();
        var playback = session.StartPlayback(PatternOf(1, 2), token: TestContext.CancellationToken);
        await playback.PauseAsync();
        Link.Notify(0xB1, 0, 20, 0);
        Assert.ThrowsExactly<SafetyLimitException>(playback.Resume);
        await session.StopAsync(TestContext.CancellationToken);
        Assert.ThrowsExactly<InvalidOperationException>(playback.Resume);
        await Assert.ThrowsAsync<OperationCanceledException>(() => playback.Completion);
        Assert.AreEqual(15, Link.Writes.Last().Data[1] & 15);
    }

    [TestMethod]
    public async Task DisconnectAndReplacementRejectOldHandles()
    {
        await using var session = await Open();
        var first = session.StartPlayback(PatternOf(1, 2), token: TestContext.CancellationToken);
        await first.PauseAsync();
        var second = session.StartPlayback(PatternOf(3, 4), token: TestContext.CancellationToken);
        await Assert.ThrowsAsync<OperationCanceledException>(() => first.Completion);
        Assert.AreEqual(PlaybackEndReason.Replaced, first.EndReason);
        await first.StopAsync();
        Assert.AreSame(second, session.CurrentPlayback);
        Assert.ThrowsExactly<InvalidOperationException>(first.Resume);
        await second.PauseAsync();
        Link.Drop();
        Assert.ThrowsExactly<InvalidOperationException>(second.Resume);
        await Assert.ThrowsAsync<OperationCanceledException>(() => second.Completion);
        Assert.AreEqual(PlaybackEndReason.LinkLost, second.EndReason);
    }

    [TestMethod]
    public async Task
        ContinuousPlaybackRejectsAccidentalReplacementAndStopsWithoutChangingIntensity()
    {
        await using var session = await Open();
        var token = TestContext.CancellationToken;
        Link.Notify(0xB1, 0, 4, 0);
        var repeated = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        Link.OnWrite = (data, _) =>
        {
            if (data[8] == 1 && Link.Writes.Count >= 4) repeated.TrySetResult();
            return Task.CompletedTask;
        };
        await using var events = session
            .SessionEventsAsync(token)
            .GetAsyncEnumerator(TestContext.CancellationToken);
        var started = events.MoveNextAsync();
        var handle = session.StartPlayback(PatternOf(1, 2), new PlaybackOptions(null), token);
        Assert.IsTrue(await started);
        Assert.AreEqual(new CoyoteV3Event.PlaybackStarted(handle.Id), events.Current);
        Assert.ThrowsExactly<InvalidOperationException>(() =>
            session.StartPlayback(PatternOf(3), new PlaybackOptions(), token));
        await _clock.AdvanceAsync(100);
        await _clock.AdvanceAsync(100);
        await repeated.Task.WaitAsync(TimeSpan.FromSeconds(2), token);
        await handle.StopAsync();
        await Assert.ThrowsAsync<OperationCanceledException>(() => handle.Completion);
        Assert.IsTrue(handle.IsFinished);
        Assert.AreEqual(PlaybackEndReason.Stopped, handle.EndReason);
        Assert.IsTrue(await events.MoveNextAsync());
        Assert.AreEqual(
            new CoyoteV3Event.PlaybackFinished(handle.Id, PlaybackEndReason.Stopped),
            events.Current);
        Assert.AreEqual(4, session.State.Actual!.Value.A.Value);
        Assert.AreEqual(0, Link.Writes.Last().Data[1]);
        Assert.AreSequenceEqual(
            new byte[]
            {
                1,
                2,
                1,
                0
            },
            [.. Link.Writes.Skip(1).Select(w => w.Data[8])]);
    }

    [TestMethod]
    public async Task LagAndShutdownHaveDistinctTerminalReasons()
    {
        await using var session = await Open();
        var handle = session.StartPlayback(PatternOf(1, 2), token: TestContext.CancellationToken);
        await _clock.AdvanceAsync(701);
        await Assert.ThrowsAsync<TimeoutException>(() => handle.Completion);
        Assert.AreEqual(PlaybackEndReason.SchedulerLag, handle.EndReason);
        var next = session.StartPlayback(PatternOf(3), token: TestContext.CancellationToken);
        await session.DisposeAsync();
        Assert.AreEqual(PlaybackEndReason.Shutdown, next.EndReason);
    }

    [TestMethod]
    public void CursorKeepsFractionalTimeAcrossFramesAndWrapsOnlyWhenRequested()
    {
        var pattern = PatternOf(1, 2);
        var cursor = pattern.CreateCursor(2);
        Assert.AreEqual(pattern[0], cursor.Advance(TimeSpan.FromMilliseconds(99)));
        Assert.AreEqual(pattern[1], cursor.Advance(TimeSpan.FromMilliseconds(1)));
        Assert.AreEqual(pattern[0], cursor.Advance(TimeSpan.FromMilliseconds(100)));
        Assert.IsNull(cursor.Advance(TimeSpan.FromMilliseconds(200)));
        cursor.Reset();
        Assert.AreEqual(0, cursor.FrameIndex);
        Assert.AreEqual(
            pattern[1],
            pattern.CreateCursor(null).Advance(TimeSpan.FromMilliseconds(500)));
        Assert.AreEqual(13, PulseInterval.FromHz(80).Milliseconds);
        Assert.AreEqual(20d, new PulseInterval(50).Hertz);
        Assert.ThrowsExactly<ArgumentOutOfRangeException>(() => PulseInterval.FromHz(double.NaN));
    }

    [TestMethod]
    public async Task FailedPauseWriteFaultsPlayback()
    {
        await using var session = await Open();
        var playback = session.StartPlayback(PatternOf(1, 2), token: TestContext.CancellationToken);
        Link.OnWrite = (_, _) => throw new IOException();
        await Assert.ThrowsAsync<TransportException>(playback.PauseAsync);
        await Assert.ThrowsAsync<TransportException>(() => playback.Completion);
        Assert.ThrowsExactly<InvalidOperationException>(playback.Resume);
    }

    [TestMethod]
    public async Task TimingReportsExpiredFramesAndSessionPauseEndsPlayback()
    {
        await using var session = await Open();
        var tick =
            new TaskCompletionSource<PlaybackTiming>(
                TaskCreationOptions.RunContinuationsAsynchronously);
        session.PlaybackTick += value =>
        {
            if (value.SkippedFrames > 0) tick.TrySetResult(value);
        };
        var playing = session.PlayAsync(
            PatternOf(1, 2, 3, 4),
            token: TestContext.CancellationToken);
        await _clock.AdvanceAsync(310);
        Assert.AreEqual(
            new PlaybackTiming(TimeSpan.FromMilliseconds(210), 2),
            await tick.Task.WaitAsync(TimeSpan.FromSeconds(2), TestContext.CancellationToken));
        await session.PauseAsync();
        await Assert.ThrowsAsync<OperationCanceledException>(() => playing);
        Assert.AreEqual(0, Link.Writes.Last().Data[8]);
    }

    private sealed class ManualClock : IPlaybackClock
    {
        private readonly Channel<TaskCompletionSource> _delays =
            System.Threading.Channels.Channel.CreateUnbounded<TaskCompletionSource>();

        public TimeSpan Elapsed { get; set; }

        public Task DelayAsync(TimeSpan delay, CancellationToken token)
        {
            var completion =
                new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            _delays.Writer.TryWrite(completion);
            return completion.Task.WaitAsync(token);
        }

        public async Task AdvanceAsync(int milliseconds)
        {
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(2));
            var next = await _delays.Reader.ReadAsync(timeout.Token);
            Elapsed += TimeSpan.FromMilliseconds(milliseconds);
            next.SetResult();
        }
    }
}