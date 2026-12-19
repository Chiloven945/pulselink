using PulseLink.Patterns;
using PulseLink.Protocol.Coyote.V3;
using PulseLink.Transport;

namespace PulseLink.Runtime;

public sealed partial class CoyoteV3Session
{
    private const long Period = Pattern.FrameMilliseconds * TimeSpan.TicksPerMillisecond;
    private readonly EventStream<PlaybackTiming> _timings = new();
    private long _nextPlaybackId;
    private PlaybackHandle? _playback;
    private Task _player = Task.CompletedTask;

    public PlaybackHandle? CurrentPlayback
    {
        get
        {
            lock (_sync)
            {
                return _playback?.Lifetime.IsCancellationRequested == false ? _playback : null;
            }
        }
    }

    public event Action<PlaybackTiming> PlaybackTick
    {
        add => _timings.Received += value;
        remove => _timings.Received -= value;
    }

    /// <summary>Replaces the current pattern and completes when the final frame expires.</summary>
    public Task PlayAsync(Pattern pattern, int loops = 1, CancellationToken token = default)
    {
        return StartPlayback(pattern, loops, token).Completion;
    }

    /// <summary>Starts a new timeline. Use the returned handle to pause and resume it.</summary>
    public PlaybackHandle StartPlayback(
        Pattern pattern,
        int loops = 1,
        CancellationToken token = default)
    {
#if NET8_0_OR_GREATER
        ArgumentOutOfRangeException.ThrowIfLessThan(loops, 1);
#else
        if (loops < 1) throw new ArgumentOutOfRangeException(nameof(loops));
#endif
        return StartPlayback(pattern, new PlaybackOptions(loops, true), token);
    }

    public PlaybackHandle StartPlayback(
        Pattern pattern,
        PlaybackOptions options,
        CancellationToken token = default)
    {
#if NET8_0_OR_GREATER
        ArgumentNullException.ThrowIfNull(pattern);
        ArgumentNullException.ThrowIfNull(options);
#else
        if (pattern == null) throw new ArgumentNullException(nameof(pattern));
        if (options == null) throw new ArgumentNullException(nameof(options));
#endif
        if (options.Loops is <= 0) throw new ArgumentOutOfRangeException(nameof(options));
        token.ThrowIfCancellationRequested();
        lock (_sync)
        {
            var previous = CurrentPlayback;
            if (previous != null && !options.Replace)
                throw new InvalidOperationException("A playback is already active.");
            var handle = new PlaybackHandle(
                this,
                ++_nextPlaybackId,
                pattern,
                options.Loops,
                Begin(token));
            _playback = handle;
            if (previous != null)
            {
                previous.RequestedEnd ??= PlaybackEndReason.Replaced;
                previous.Lifetime.Cancel();
            }

            Update(
                _state with
                {
                    Playing = true
                });
            _events.Publish(new CoyoteV3Event.PlaybackStarted(handle.Id));
            _player = handle.Completion = TrackPlaybackAsync(_link!, handle, _generation.Token);
            return handle;
        }
    }

    /// <summary>Ends the current timeline. Use PlaybackHandle.PauseAsync to retain a position.</summary>
    public Task PauseAsync()
    {
        lock (_sync)
        {
            return _playback == null ? Task.CompletedTask : StopPlaybackAsync(_playback);
        }
    }

    internal Task StopPlaybackAsync(PlaybackHandle handle)
    {
        lock (_sync)
        {
            if (CurrentPlayback == handle)
            {
                handle.RequestedEnd ??= PlaybackEndReason.Stopped;
                handle.Lifetime.Cancel();
            }

            return WaitForPauseAsync(handle.Completion);
        }
    }

    private static async Task WaitForPauseAsync(Task task)
    {
        try
        {
            await task.ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
        }
    }

    internal PlaybackPosition PositionOf(PlaybackHandle handle)
    {
        lock (_sync)
        {
            var count = handle.Pattern.Count;
            return new PlaybackPosition(
                (int)Math.Min(int.MaxValue, handle.Next / count),
                (int)(handle.Next % count),
                handle.Paused?.Task.IsCompletedSuccessfully == true);
        }
    }

    private void RequireCurrent(PlaybackHandle handle)
    {
        if (_playback != handle
            || handle.Lifetime.IsCancellationRequested
            || _lifetime.IsCancellationRequested)
            throw new InvalidOperationException("Playback has ended.");
    }

    internal Task PauseAsync(PlaybackHandle handle)
    {
        lock (_sync)
        {
            RequireCurrent(handle);
            if (handle.Paused is { } pending) return pending.Task;
            var paused =
                new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            handle.Paused = paused;
            handle.Segment.Cancel();
            return paused.Task;
        }
    }

    internal void ResumePlayback(PlaybackHandle handle)
    {
        lock (_sync)
        {
            RequireCurrent(handle);
            if (handle.Paused?.Task.IsCompletedSuccessfully != true)
                throw new InvalidOperationException("Await the handle pause before resuming.");
            if (handle.Next < handle.Total)
                ValidateFrame(handle.Pattern[(int)(handle.Next % handle.Pattern.Count)]);
            handle.Segment.Dispose();
            handle.Segment = CancellationTokenSource.CreateLinkedTokenSource(handle.Lifetime.Token);
            handle.Paused = null;
            Update(
                _state with
                {
                    Playing = true
                });
            handle.ResumeSignal!.SetResult(true);
            handle.ResumeSignal = null;
        }
    }

    private async Task TrackPlaybackAsync(
        IGattConnection current,
        PlaybackHandle handle,
        CancellationToken sessionToken)
    {
        var reason = PlaybackEndReason.Completed;
        try
        {
            await PlayCoreAsync(current, handle, sessionToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            reason = PlaybackEndReason.Cancelled;
            throw;
        }
        catch
        {
            reason = PlaybackEndReason.Failed;
            throw;
        }
        finally
        {
            lock (_sync)
            {
                if (reason == PlaybackEndReason.Failed
                    && handle.RequestedEnd == PlaybackEndReason.Stopped)
                    handle.RequestedEnd = PlaybackEndReason.Failed;
                handle.RequestedEnd ??= reason;
                _events.Publish(
                    new CoyoteV3Event.PlaybackFinished(handle.Id, handle.RequestedEnd.Value));
            }
        }
    }

    private async Task PlayCoreAsync(
        IGattConnection current,
        PlaybackHandle handle,
        CancellationToken sessionToken)
    {
        var token = handle.Lifetime.Token;
        var buffer = new byte[B0Command.Size];
        try
        {
            while (true)
                try
                {
                    await PlaySegmentAsync(current, handle, buffer, handle.Segment.Token)
                        .ConfigureAwait(false);
                    return;
                }
                catch (OperationCanceledException) when (handle.Segment.IsCancellationRequested)
                {
                    token.ThrowIfCancellationRequested();
                    await SendAsync(current, default(B0Command).Encode(), token)
                        .ConfigureAwait(false);
                    var resume = new TaskCompletionSource<bool>(
                        TaskCreationOptions.RunContinuationsAsynchronously);
                    lock (_sync)
                    {
                        token.ThrowIfCancellationRequested();
                        handle.ResumeSignal = resume;
                        Update(
                            _state with
                            {
                                Playing = false
                            });
                        handle.Paused!.SetResult(true);
                    }

                    await using var cancel = token.Register(() => resume.TrySetCanceled(token));
                    await resume.Task.ConfigureAwait(false);
                }
        }
        catch (Exception error) when (error is not OperationCanceledException)
        {
            lock (_sync)
            {
                handle.Paused?.TrySetException(error);
                if (_playback == handle && current == _link)
                    Update(
                        _state with
                        {
                            LastError = error
                        });
            }

            throw;
        }
        finally
        {
            Task? silence = null;
            lock (_sync)
            {
                handle.Paused?.TrySetCanceled();
                handle.Paused = null;
                if (_playback == handle)
                {
                    _playback = null;
                    Update(
                        _state with
                        {
                            Playing = false
                        });
                    if (!sessionToken.IsCancellationRequested && handle.ResumeSignal == null)
                        silence = SendAsync(current, default(B0Command).Encode(), sessionToken);
                }
            }

            handle.Segment.Dispose();
            handle.Lifetime.Dispose();
            if (silence != null) await silence.ConfigureAwait(false);
        }
    }

    private async Task PlaySegmentAsync(
        IGattConnection current,
        PlaybackHandle handle,
        byte[] buffer,
        CancellationToken token)
    {
        var start = _clock.Elapsed;
        var first = handle.Next;
        var due = TimeSpan.Zero;
        while (true)
        {
            token.ThrowIfCancellationRequested();
            var elapsed = _clock.Elapsed - start;
            if (elapsed < due)
            {
                var delay = due - elapsed;
                await _clock
                    .DelayAsync(
                        delay < TimeSpan.FromMilliseconds(1)
                            ? TimeSpan.FromMilliseconds(1)
                            : delay,
                        token)
                    .ConfigureAwait(false);
                continue;
            }

            await _writes.WaitAsync(token).ConfigureAwait(false);
            try
            {
                elapsed = _clock.Elapsed - start;
                var index = Math.Min(first + elapsed.Ticks / Period, handle.Total);
                var delay = elapsed - due;
                lock (_sync)
                {
                    token.ThrowIfCancellationRequested();
                    if (index < handle.Total
                        || index > handle.Next
                        || delay > _options.LagThreshold)
                        _timings.Publish(new PlaybackTiming(delay, index - handle.Next));
                    if (delay > _options.LagThreshold)
                    {
                        handle.RequestedEnd = PlaybackEndReason.SchedulerLag;
                        _events.Publish(new CoyoteV3Event.SchedulerLag(handle.Id, delay));
                        throw new TimeoutException("Playback exceeded the lag threshold.");
                    }

                    if (index == handle.Total)
                    {
                        handle.Next = index;
                        return;
                    }

                    var frame = handle.Pattern[(int)(index % handle.Pattern.Count)];
                    ValidateFrame(frame);
                    new B0Command(0, default, default, frame).WriteTo(buffer);
                }

                await WriteLockedAsync(current, buffer).ConfigureAwait(false);
                lock (_sync)
                {
                    handle.Next = index + 1;
                }

                due = TimeSpan.FromTicks((index - first + 1) * Period);
            }
            finally
            {
                _writes.Release();
            }
        }
    }

    private void ValidateFrame(PatternFrame frame)
    {
        ValidateWaveform(frame.A, Channel.A);
        ValidateWaveform(frame.B, Channel.B);
    }

    private void ValidateWaveform(WaveformFrame frame, Channel channel)
    {
        if (!frame.IsActive) return;
        var limit = Math.Min(
            _options.Safety.MaxIntensity[channel].Value,
            _settings.SoftLimits[channel].Value);
        if (limit == 0 || _state.Actual is not { } actual || actual[channel].Value > limit)
            throw new SafetyLimitException();
    }
}