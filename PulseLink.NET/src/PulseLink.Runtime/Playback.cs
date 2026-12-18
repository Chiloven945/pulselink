using PulseLink.Patterns;
using PulseLink.Protocol.Coyote.V3;
using PulseLink.Transport;

namespace PulseLink.Runtime;

public sealed partial class CoyoteV3Session
{
    private CancellationTokenSource? _playback;
    private Task _player = Task.CompletedTask;

    /// <summary>
    /// Replaces the current pattern and completes when the final frame expires.
    /// Cancellation silences this pattern.
    /// </summary>
    public Task PlayAsync(Pattern pattern, int loops = 1, CancellationToken token = default)
    {
#if NET8_0_OR_GREATER
        ArgumentNullException.ThrowIfNull(pattern);
        ArgumentOutOfRangeException.ThrowIfLessThan(loops, 1);
#else
        if (pattern == null) throw new ArgumentNullException(nameof(pattern));
        if (loops < 1) throw new ArgumentOutOfRangeException(nameof(loops));
#endif
        token.ThrowIfCancellationRequested();
        lock (_sync)
        {
            var request = Begin(token);
            _playback?.Cancel();
            _playback = request;
            Update(
                _state with
                {
                    Playing = true
                });
            return _player = PlayCoreAsync(_link!, pattern, loops, request, _generation.Token);
        }
    }

    public Task PauseAsync()
    {
        lock (_sync)
        {
            if (_playback == null) return Task.CompletedTask;
            _playback.Cancel();
            return WaitForPauseAsync(_player);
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

    private async Task PlayCoreAsync(
        IGattConnection current,
        Pattern pattern,
        int loops,
        CancellationTokenSource request,
        CancellationToken sessionToken)
    {
        var token = request.Token;
        var start = _clock.Elapsed;
        var due = TimeSpan.Zero;
        var buffer = new byte[B0Command.Size];
        try
        {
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
                    if (elapsed - due > _options.LagThreshold)
                    {
                        var error = new TimeoutException("Playback exceeded the lag threshold.");
                        lock (_sync)
                        {
                            Update(
                                _state with
                                {
                                    LastError = error
                                });
                        }

                        throw error;
                    }

                    if (pattern.At(elapsed, loops) is not { } frame) break;
                    lock (_sync)
                    {
                        token.ThrowIfCancellationRequested();
                        ValidateWaveform(frame.A, Channel.A);
                        ValidateWaveform(frame.B, Channel.B);
                    }

                    new B0Command(0, default, default, frame).WriteTo(buffer);
                    await WriteLockedAsync(current, buffer).ConfigureAwait(false);
                }
                finally
                {
                    _writes.Release();
                }

                const long period = Pattern.FrameMilliseconds * TimeSpan.TicksPerMillisecond;
                due = TimeSpan.FromTicks((elapsed.Ticks / period + 1) * period);
            }
        }
        finally
        {
            Task? silence = null;
            lock (_sync)
            {
                if (_playback == request)
                {
                    _playback = null;
                    Update(
                        _state with
                        {
                            Playing = false
                        });
                    if (!sessionToken.IsCancellationRequested)
                        silence = SendAsync(current, default(B0Command).Encode(), sessionToken);
                }
            }

            request.Dispose();
            if (silence != null) await silence.ConfigureAwait(false);
        }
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