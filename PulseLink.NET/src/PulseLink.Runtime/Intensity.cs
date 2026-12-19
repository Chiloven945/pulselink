using PulseLink.Protocol.Coyote.V3;
using PulseLink.Transport;

namespace PulseLink.Runtime;

public sealed partial class CoyoteV3Session
{
    private TaskCompletionSource<ChannelPair<Intensity>>? _pending;
    private int _queued;
    private int _sequence;

    /// <summary>
    /// Cancels queued output and waits for a matching zero acknowledgement. Once started
    /// the stop runs to completion.
    /// </summary>
    public Task StopAsync(CancellationToken token = default)
    {
        lock (_sync)
        {
            if (_stopping is { IsCompleted: false })
                return _stopping;

            token.ThrowIfCancellationRequested();
            if (_state.Connection != ConnectionState.Ready)
                throw new DeviceDisconnectedException();

            if (CurrentPlayback is { } active)
                active.RequestedEnd ??= _lifetime.IsCancellationRequested
                    ? PlaybackEndReason.Shutdown
                    : PlaybackEndReason.Stopped;
            _generation.Cancel();
            _generation.Dispose();
            _generation = new CancellationTokenSource();
            Update(
                _state with
                {
                    Playing = false
                });
            return _stopping = ZeroAsync();
        }
    }

    public Task<ChannelPair<Intensity>> SetIntensityAsync(
        Channel channel,
        Intensity value,
        CancellationToken token = default)
    {
        return ChangeAsync(channel, IntensityOperation.Set(value), token);
    }

    public Task<ChannelPair<Intensity>> AdjustIntensityAsync(
        Channel channel,
        IntensityDelta delta,
        CancellationToken token = default)
    {
        return ChangeAsync(channel, IntensityOperation.Adjust(delta), token);
    }

    private async Task<ChannelPair<Intensity>> ChangeAsync(
        Channel channel,
        IntensityOperation op,
        CancellationToken token)
    {
        if (channel is not (Channel.A or Channel.B))
            throw new ArgumentOutOfRangeException(nameof(channel));

        using var request = Begin(token);
        if (Interlocked.Increment(ref _queued) > 64)
        {
            Interlocked.Decrement(ref _queued);
            throw new InvalidOperationException("Intensity queue is full.");
        }

        try
        {
            return await RequestAsync(
                    channel == Channel.A ? op : default,
                    channel == Channel.B ? op : default,
                    request.Token)
                .ConfigureAwait(false);
        }
        finally
        {
            Interlocked.Decrement(ref _queued);
        }
    }

    private async Task<ChannelPair<Intensity>> RequestAsync(
        IntensityOperation a,
        IntensityOperation b,
        CancellationToken token)
    {
        await _intensity.WaitAsync(token).ConfigureAwait(false);
        try
        {
            var ack = new TaskCompletionSource<ChannelPair<Intensity>>(
                TaskCreationOptions.RunContinuationsAsynchronously);
            IGattConnection? current = null;
            try
            {
                await _writes.WaitAsync(token).ConfigureAwait(false);
                try
                {
                    byte[] command;
                    lock (_sync)
                    {
                        token.ThrowIfCancellationRequested();
                        _options.Safety.Validate(Channel.A, a, _state.Actual, _settings);
                        _options.Safety.Validate(Channel.B, b, _state.Actual, _settings);
                        current = _link ?? throw new DeviceDisconnectedException();
                        _sequence = _sequence % 15 + 1;
                        command = new B0Command(_sequence, a, b).Encode();
                        _pending = ack;
                        Update(
                            _state with
                            {
                                PendingSequence = _sequence
                            });
                    }

                    await WriteLockedAsync(current, command).ConfigureAwait(false);
                }
                finally
                {
                    _writes.Release();
                }

                using var timeout = new CancellationTokenSource(_options.AckTimeout);
                await using var timer = timeout.Token.Register(() =>
                    ack.TrySetException(new IntensityAckTimeoutException()));
                await using var cancel = token.Register(() =>
                    ack.TrySetCanceled(token));
                return await ack.Task.ConfigureAwait(false);
            }
            catch (Exception error)
            {
                lock (_sync)
                {
                    if (current != null && _link == current)
                    {
                        if (error is IntensityAckTimeoutException)
                            _events.Publish(new CoyoteV3Event.AckTimeout(_sequence));
                        Update(
                            _state with
                            {
                                PendingSequence = null,
                                Actual = null,
                                LastError = error
                            });
                    }
                }

                throw;
            }
            finally
            {
                lock (_sync)
                {
                    _pending = null;
                }
            }
        }
        finally
        {
            _intensity.Release();
        }
    }

    public Task ConfigureAsync(BfCommand command, CancellationToken token = default)
    {
#if NET8_0_OR_GREATER
        ArgumentNullException.ThrowIfNull(command);
#else
        if (command == null) throw new ArgumentNullException(nameof(command));
#endif
        return ChangeSettingsAsync(_ => command, token);
    }

    /// <summary>Writes a persistent BF soft limit, preserving the other channel and balances.</summary>
    public Task SetSoftLimitAsync(
        Channel channel,
        Intensity limit,
        CancellationToken token = default)
    {
        return ChangeSettingsAsync(
            settings => settings with
            {
                SoftLimits = settings.SoftLimits.With(channel, limit)
            },
            token);
    }

    public Task SetBalanceAsync(
        ChannelPair<byte> frequency,
        ChannelPair<byte> intensity,
        CancellationToken token = default)
    {
        return ChangeSettingsAsync(
            settings => settings with
            {
                FrequencyA = frequency.A,
                FrequencyB = frequency.B,
                BalanceA = intensity.A,
                BalanceB = intensity.B
            },
            token);
    }

    private async Task ChangeSettingsAsync(
        Func<BfCommand, BfCommand> change,
        CancellationToken token)
    {
        using var request = Begin(token);
        await _intensity.WaitAsync(request.Token).ConfigureAwait(false);
        try
        {
            await _writes.WaitAsync(request.Token).ConfigureAwait(false);
            try
            {
                IGattConnection current;
                BfCommand command;
                lock (_sync)
                {
                    request.Token.ThrowIfCancellationRequested();
                    current = _link ?? throw new DeviceDisconnectedException();
                    command = change(_settings);
                }

                await WriteLockedAsync(current, command.Encode()).ConfigureAwait(false);
                lock (_sync)
                {
                    if (_link != current) throw new DeviceDisconnectedException();
                    _settings = command;
                    Update(
                        _state with
                        {
                            AppliedSettings = command
                        });
                }
            }
            finally
            {
                _writes.Release();
            }
        }
        finally
        {
            _intensity.Release();
        }
    }

    private async Task ZeroAsync()
    {
        var zero = IntensityOperation.Set(default);
        var result = await RequestAsync(zero, zero, CancellationToken.None).ConfigureAwait(false);
        if (result != default)
            throw new PulseLinkException("Device acknowledged a nonzero intensity.");
    }
}