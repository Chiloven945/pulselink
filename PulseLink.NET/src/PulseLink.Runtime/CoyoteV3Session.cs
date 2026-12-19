using PulseLink.Protocol.Coyote.V3;
using PulseLink.Transport;

namespace PulseLink.Runtime;

public sealed partial class CoyoteV3Session : IDeviceSession
{
    private static readonly GattAddress Command = new(0x180C, 0x150A);
    private static readonly GattAddress Response = new(0x180C, 0x150B);
    private static readonly GattAddress Battery = new(0x180A, 0x1500);
    private readonly IBluetoothCentral _central;
    private readonly EventStream<CoyoteV3State> _changes = new();
    private readonly IPlaybackClock _clock;
    private readonly EventStream<CoyoteV3Event> _events = new();
    private readonly SemaphoreSlim _intensity = new(1, 1);
    private readonly CancellationTokenSource _lifetime = new();
    private readonly CoyoteV3Options _options;
    private readonly List<IAsyncDisposable> _subscriptions = [];
    private readonly Lock _sync = new();
    private readonly SemaphoreSlim _writes = new(1, 1);
    private long _batteryRevision;
    private Task? _closing;
    private Action? _disconnectHandler;
    private CancellationTokenSource _generation = new();
    private IGattConnection? _link;
    private Task _recovery = Task.CompletedTask;
    private bool _releaseOnly;
    private BfCommand _settings;
    private CoyoteV3State _state = new(ConnectionState.Connecting);
    private Task? _stopping;

    private CoyoteV3Session(
        IBluetoothCentral central,
        DeviceId device,
        CoyoteV3Options options,
        IPlaybackClock clock)
    {
        options.Validate();
        _central = central;
        DeviceId = device;
        _options = options;
        _clock = clock;
        _settings = options.Settings;
    }

    public CoyoteV3State State
    {
        get
        {
            lock (_sync)
            {
                return _state;
            }
        }
    }

    public DeviceId DeviceId { get; }
    public DeviceKind Kind => DeviceKind.CoyoteV3;
    public ConnectionState Connection => State.Connection;

    public ValueTask DisposeAsync()
    {
        lock (_sync)
        {
            return new ValueTask(_closing ??= CloseAsync());
        }
    }

    public event Action<CoyoteV3State> StateChanged
    {
        add => _changes.Received += value;
        remove => _changes.Received -= value;
    }

    public IAsyncEnumerable<CoyoteV3State> EventsAsync(CancellationToken token = default)
    {
        return _changes.ReadAsync(token);
    }

    public event Action<CoyoteV3Event> SessionEvent
    {
        add => _events.Received += value;
        remove => _events.Received -= value;
    }

    public IAsyncEnumerable<CoyoteV3Event> SessionEventsAsync(CancellationToken token = default)
    {
        return _events.ReadAsync(token);
    }

    public async Task<BatteryLevel> RefreshBatteryAsync(CancellationToken token = default)
    {
        using var request = Begin(token);
        await _writes.WaitAsync(request.Token).ConfigureAwait(false);
        try
        {
            IGattConnection current;
            long revision;
            lock (_sync)
            {
                request.Token.ThrowIfCancellationRequested();
                current = _link ?? throw new DeviceDisconnectedException();
                revision = _batteryRevision;
            }

            request.CancelAfter(_options.WriteTimeout);
            var bytes = await current.ReadAsync(Battery, request.Token).ConfigureAwait(false);
            var level = BatteryCodec.Decode(bytes);
            lock (_sync)
            {
                request.Token.ThrowIfCancellationRequested();
                if (_link != current) throw new DeviceDisconnectedException();
                if (revision != _batteryRevision && _state.Battery is { } newer) return newer;
                Update(
                    _state with
                    {
                        Battery = level
                    });
                return level;
            }
        }
        finally
        {
            _writes.Release();
        }
    }

    public static async Task<CoyoteV3Session> ConnectAsync(
        IBluetoothCentral central,
        DeviceId device,
        CoyoteV3Options? options = null,
        IPlaybackClock? clock = null,
        CancellationToken token = default)
    {
        var session = new CoyoteV3Session(
            central,
            device,
            options ?? new CoyoteV3Options(),
            clock ?? new PlaybackClock());
        try
        {
            await session.InitializeAsync(token).ConfigureAwait(false);
            return session;
        }
        catch
        {
            await session.DisposeAsync().ConfigureAwait(false);
            throw;
        }
    }

    private void Update(CoyoteV3State next)
    {
        _state = next;
        _changes.Publish(next);
    }

    private async Task InitializeAsync(CancellationToken token)
    {
        var current = await _central.ConnectAsync(DeviceId, token).ConfigureAwait(false);
        lock (_sync)
        {
            _link = current;
            token.ThrowIfCancellationRequested();
            Update(new CoyoteV3State(ConnectionState.Initializing));
            _disconnectHandler = () => Disconnected(current);
            current.Disconnected += _disconnectHandler;
        }

        current.Require(Command, GattProperties.Write | GattProperties.WriteWithoutResponse);
        current.Require(Response, GattProperties.Notify);
        current.Require(Battery, GattProperties.Read);
        current.Require(Battery, GattProperties.Notify);
        _subscriptions.Add(
            await current
                .SubscribeAsync(
                    Response,
                    data => Receive(current, false, data),
                    token)
                .ConfigureAwait(false));
        _subscriptions.Add(
            await current
                .SubscribeAsync(
                    Battery,
                    data => Receive(current, true, data),
                    token)
                .ConfigureAwait(false));
        var level =
            BatteryCodec.Decode(await current.ReadAsync(Battery, token).ConfigureAwait(false));
        await SendAsync(current, _settings.Encode(), token).ConfigureAwait(false);
        lock (_sync)
        {
            token.ThrowIfCancellationRequested();
            if (_state.Connection != ConnectionState.Initializing)
                throw new DeviceDisconnectedException();

            Update(
                _state with
                {
                    Connection = ConnectionState.Ready,
                    Battery = _state.Battery ?? level,
                    AppliedSettings = _settings
                });
        }
    }

    private void Receive(
        IGattConnection source,
        bool battery,
        ReadOnlyMemory<byte> data)
    {
        lock (_sync)
        {
            if (source != _link
                || _state.Connection is not (ConnectionState.Ready
                    or ConnectionState.Initializing
                    or ConnectionState.Closing)) return;

            try
            {
                if (battery)
                {
                    var level = BatteryCodec.Decode(data.Span);
                    _batteryRevision++;
                    Update(
                        _state with
                        {
                            Battery = level
                        });
                    return;
                }

                var response = B1Response.Decode(data.Span);
                var match = response.Sequence == _state.PendingSequence && _pending != null;
                if (!match && response.Sequence != 0 && _state.PendingSequence is { } expected)
                    _events.Publish(
                        new CoyoteV3Event.SequenceMismatch(expected, response.Sequence));
                Update(
                    _state with
                    {
                        LastResponse = response,
                        Actual = response.Actual,
                        PendingSequence = match ? null : _state.PendingSequence
                    });
                if (match) _pending!.TrySetResult(response.Actual);
            }
            catch (ProtocolException error)
            {
                Update(
                    _state with
                    {
                        LastError = error
                    });
            }
        }
    }

    private void Disconnected(IGattConnection source)
    {
        lock (_sync)
        {
            if (source != _link)
                return;

            var previous = _state.Connection;
            if (previous is not (ConnectionState.Ready
                or ConnectionState.Initializing
                or ConnectionState.Closing))
                return;

            var error = new DeviceDisconnectedException();
            Update(new CoyoteV3State(ConnectionState.Degraded, LastError: error));
            _pending?.TrySetException(error);
            if (CurrentPlayback is { } active) active.RequestedEnd ??= PlaybackEndReason.LinkLost;
            _generation.Cancel();
            if (previous == ConnectionState.Ready && !_lifetime.IsCancellationRequested)
                ScheduleRecovery(_options.Reconnect.MaxAttempts, false);
        }
    }

    /// <summary>
    /// Joins recovery or starts a fresh connection after link loss. Cancellation ends
    /// only this wait.
    /// </summary>
    public async Task ReconnectAsync(CancellationToken token = default)
    {
        token.ThrowIfCancellationRequested();
        Task recovery;
        lock (_sync)
        {
            if (_closing == null && !_lifetime.IsCancellationRequested)
            {
                if (_state.Connection == ConnectionState.Ready)
                    return;
                if (_recovery.IsCompleted || _releaseOnly)
                    ScheduleRecovery(Math.Max(1, _options.Reconnect.MaxAttempts), true);
                recovery = _recovery;
            }
            else
            {
                throw new ObjectDisposedException(nameof(CoyoteV3Session));
            }
        }

        if (token.CanBeCanceled && !recovery.IsCompleted)
        {
            var cancelled =
                new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            await using var registration = token.Register(() => cancelled.TrySetCanceled(token));
            await Task.WhenAny(recovery, cancelled.Task).ConfigureAwait(false);
            token.ThrowIfCancellationRequested();
        }

        await recovery.ConfigureAwait(false);
        var state = State;
        if (state.Connection != ConnectionState.Ready)
            throw new TransportException("Coyote reconnection failed.", state.LastError);
    }

    private void ScheduleRecovery(int attempts, bool immediate)
    {
        _releaseOnly = attempts == 0;
        var prior = _recovery;
        _recovery = Task.Run(async () =>
        {
            await prior.ConfigureAwait(false);
            await RecoverAsync(attempts, immediate).ConfigureAwait(false);
        });
    }

    private async Task RecoverAsync(int attempts, bool immediate)
    {
        var token = _lifetime.Token;
        var policy = _options.Reconnect;
        var delay = policy.InitialDelayMs;
        await ReleaseAsync().ConfigureAwait(false);
        for (var attempt = 0;
             attempt < attempts && !token.IsCancellationRequested;
             attempt++)
            try
            {
                var wait = immediate && attempt == 0
                    ? TimeSpan.Zero
                    : TimeSpan.FromMilliseconds(delay);
                lock (_sync)
                {
                    _events.Publish(new CoyoteV3Event.Reconnecting(attempt + 1, wait));
                    Update(
                        _state with
                        {
                            Connection = ConnectionState.Reconnecting
                        });
                }

                if (wait > TimeSpan.Zero)
                    await _clock.DelayAsync(wait, token).ConfigureAwait(false);
                await _intensity.WaitAsync(token).ConfigureAwait(false);
                try
                {
                    lock (_sync)
                    {
                        _generation.Dispose();
                        _generation = new CancellationTokenSource();
                    }

                    await InitializeAsync(token).ConfigureAwait(false);
                    _events.Publish(new CoyoteV3Event.Reconnected());
                    return;
                }
                finally
                {
                    _intensity.Release();
                }
            }
            catch (Exception error)
            {
                await ReleaseAsync().ConfigureAwait(false);
                lock (_sync)
                {
                    Update(new CoyoteV3State(ConnectionState.Degraded, LastError: error));
                }

                if (!immediate || attempt != 0)
                    delay = (int)Math.Min((long)delay * 2, policy.MaxDelayMs);
            }

        lock (_sync)
        {
            if (attempts > 0 && !token.IsCancellationRequested && _state.LastError is { } failure)
                _events.Publish(new CoyoteV3Event.ReconnectFailed(attempts, failure));
            Update(
                _state with
                {
                    Connection = ConnectionState.Disconnected
                });
        }
    }

    private async Task ReleaseAsync()
    {
        IGattConnection? current;
        lock (_sync)
        {
            current = _link;
            _link = null;
            if (current != null) current.Disconnected -= _disconnectHandler;
        }

        foreach (var subscription in _subscriptions)
            try
            {
                await subscription.DisposeAsync().ConfigureAwait(false);
            }
            catch (Exception error)
            {
                lock (_sync)
                {
                    Update(
                        _state with
                        {
                            LastError = error
                        });
                }
            }

        _subscriptions.Clear();
        if (current == null) return;
        try
        {
            await current.DisposeAsync().ConfigureAwait(false);
        }
        catch (Exception error)
        {
            lock (_sync)
            {
                Update(
                    _state with
                    {
                        LastError = error
                    });
            }
        }
    }

    private CancellationTokenSource Begin(CancellationToken token)
    {
        lock (_sync)
        {
            if (_closing != null || _lifetime.IsCancellationRequested)
                throw new ObjectDisposedException(nameof(CoyoteV3Session));
            if (_state.Connection != ConnectionState.Ready || _stopping is { IsCompleted: false })
                throw new InvalidOperationException("Session is not ready.");
            return CancellationTokenSource.CreateLinkedTokenSource(_generation.Token, token);
        }
    }

    private async Task SendAsync(
        IGattConnection current,
        byte[] command,
        CancellationToken token)
    {
        await _writes.WaitAsync(token).ConfigureAwait(false);
        try
        {
            token.ThrowIfCancellationRequested();
            await WriteLockedAsync(current, command).ConfigureAwait(false);
        }
        finally
        {
            _writes.Release();
        }
    }

    private async Task WriteLockedAsync(IGattConnection current, byte[] command)
    {
        using var timeout = new CancellationTokenSource(_options.WriteTimeout);
        try
        {
            await current.SendAsync(Command, command, timeout.Token).ConfigureAwait(false);
        }
        catch (Exception e)
        {
            Disconnected(current);
            throw new TransportException("Coyote command failed.", e);
        }
    }

    private async Task CloseAsync()
    {
        await _lifetime.CancelAsync();
        try
        {
            await _recovery.ConfigureAwait(false);
            Task? stop = null;
            lock (_sync)
            {
                if (_state.Connection == ConnectionState.Ready)
                {
                    stop = StopAsync();
                    Update(
                        _state with
                        {
                            Connection = ConnectionState.Closing
                        });
                }
            }

            if (stop != null) await stop.ConfigureAwait(false);
        }
        catch (Exception error)
        {
            lock (_sync)
            {
                Update(
                    _state with
                    {
                        LastError = error
                    });
            }
        }
        finally
        {
            await _generation.CancelAsync();
            try
            {
                await _player.ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception error)
            {
                lock (_sync)
                {
                    Update(
                        _state with
                        {
                            LastError = error
                        });
                }
            }

            try
            {
                await ReleaseAsync().ConfigureAwait(false);
            }
            finally
            {
                lock (_sync)
                {
                    Update(
                        new CoyoteV3State(
                            ConnectionState.Disconnected,
                            LastError: _state.LastError));
                }

                _changes.Complete();
                _events.Complete();
                _timings.Complete();
                _lifetime.Dispose();
                _generation.Dispose();
            }
        }
    }
}