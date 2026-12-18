using PulseLink.Protocol.Coyote.V3;
using PulseLink.Transport;

namespace PulseLink.Devices;

public abstract class DeviceSession : IDeviceSession
{
    protected static readonly GattAddress Command = new(0x180C, 0x150A);
    protected static readonly GattAddress Notify = new(0x180C, 0x150B);
    private static readonly GattAddress BatteryAddress = new(0x180A, 0x1500);

    private readonly List<IAsyncDisposable> _subscriptions = [];
    private readonly Lock _sync = new();
    private readonly SemaphoreSlim _writes = new(1, 1);

    private Task? _closing;
    private CancellationTokenSource _commands = new();
    private volatile ConnectionState _connection = ConnectionState.Initializing;
    private Task? _stopping;

    private protected DeviceSession(IGattConnection link, DeviceKind kind)
    {
        Link = link;
        Kind = kind;
        link.Disconnected += OnDisconnect;
    }

    protected IGattConnection Link { get; }
    public BatteryLevel? Battery { get; protected set; }
    public EventStream<Exception> Errors { get; } = new();
    public ConnectionState Connection => _connection;
    public DeviceId DeviceId => Link.DeviceId;
    public DeviceKind Kind { get; }

    public Task StopAsync(CancellationToken token = default)
    {
        lock (_sync)
        {
            if (_stopping is { IsCompleted: false }) return _stopping;
            token.ThrowIfCancellationRequested();
            if (_connection != ConnectionState.Ready) throw new DeviceDisconnectedException();
            _commands.Cancel();
            _commands.Dispose();
            _commands = new CancellationTokenSource();
            return _stopping = StopCoreAsync();
        }
    }

    public ValueTask DisposeAsync()
    {
        lock (_sync)
        {
            return new ValueTask(_closing ??= CloseAsync());
        }
    }

    private void OnDisconnect()
    {
        lock (_sync)
        {
            _connection = ConnectionState.Disconnected;
            _commands.Cancel();
            Errors.Publish(new DeviceDisconnectedException());
        }
    }

    public static async Task<DeviceSession> ConnectAsync(
        IGattConnection link,
        DeviceKind kind,
        CancellationToken token = default)
    {
        DeviceSession session = kind switch
        {
            DeviceKind.CoyoteV2 => new CoyoteV2Session(link),
            DeviceKind.Civet => new CivetSession(link),
            DeviceKind.Opossum => new OpossumSession(link),
            DeviceKind.PawPrints10 or DeviceKind.PawPrints11 => new PawPrintsSession(link, kind),
            _ => throw new ArgumentOutOfRangeException(nameof(kind))
        };
        try
        {
            if (kind != DeviceKind.CoyoteV2)
                link.Require(Command, GattProperties.Write | GattProperties.WriteWithoutResponse);

            await session.InitializeAsync(token).ConfigureAwait(false);
            if ((link.Properties(BatteryAddress) & GattProperties.Read) != 0)
                session.Battery = BatteryCodec.Decode(
                    await link.ReadAsync(BatteryAddress, token).ConfigureAwait(false));

            if ((link.Properties(BatteryAddress) & GattProperties.Notify) != 0)
                await session
                    .ListenAsync(
                        BatteryAddress,
                        bytes => session.Battery = BatteryCodec.Decode(bytes.Span),
                        token)
                    .ConfigureAwait(false);

            lock (session._sync)
            {
                if (session._connection == ConnectionState.Disconnected)
                    throw new DeviceDisconnectedException();
                session._connection = ConnectionState.Ready;
            }

            return session;
        }
        catch
        {
            await session.DisposeAsync().ConfigureAwait(false);
            throw;
        }
    }

    protected abstract Task InitializeAsync(CancellationToken token);

    protected abstract Task ZeroAsync(CancellationToken token);

    protected abstract void Complete();

    protected async Task ListenAsync(
        GattAddress address,
        Action<ReadOnlyMemory<byte>> receive,
        CancellationToken token)
    {
        Link.Require(address, GattProperties.Notify);
        _subscriptions.Add(
            await Link
                .SubscribeAsync(
                    address,
                    data =>
                    {
                        try
                        {
                            receive(data);
                        }
                        catch (ProtocolException error)
                        {
                            Errors.Publish(error);
                        }
                    },
                    token)
                .ConfigureAwait(false));
    }

    protected Task SendAsync(byte[] data, CancellationToken token)
    {
        return RunAsync(t => WriteAsync(Command, data, t), token);
    }

    protected async Task WriteAsync(GattAddress address, byte[] data, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(2));
        await Link.SendAsync(address, data, timeout.Token).ConfigureAwait(false);
    }

    protected async Task RunAsync(Func<CancellationToken, Task> action, CancellationToken token)
    {
        CancellationTokenSource request;
        lock (_sync)
        {
            if (_closing != null
                || _connection != ConnectionState.Ready
                || _stopping is { IsCompleted: false })
                throw new InvalidOperationException("Session is not ready.");
            request = CancellationTokenSource.CreateLinkedTokenSource(_commands.Token, token);
        }

        using (request)
        {
            await _writes.WaitAsync(request.Token).ConfigureAwait(false);
            try
            {
                await action(request.Token).ConfigureAwait(false);
            }
            finally
            {
                _writes.Release();
            }
        }
    }

    private async Task StopCoreAsync()
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(3));
        await _writes.WaitAsync(timeout.Token).ConfigureAwait(false);
        try
        {
            await ZeroAsync(timeout.Token).ConfigureAwait(false);
        }
        finally
        {
            _writes.Release();
        }
    }

    private async Task CloseAsync()
    {
        try
        {
            if (_connection == ConnectionState.Ready)
                await StopAsync().ConfigureAwait(false);
        }
        catch (Exception error)
        {
            Errors.Publish(error);
        }
        finally
        {
            _connection = ConnectionState.Closing;
            Link.Disconnected -= OnDisconnect;
            await _commands.CancelAsync();
            _commands.Dispose();

            foreach (var item in _subscriptions)
                try
                {
                    await item.DisposeAsync().ConfigureAwait(false);
                }
                catch (Exception error)
                {
                    Errors.Publish(error);
                }

            Complete();
            Errors.Complete();
            _connection = ConnectionState.Disconnected;
            await Link.DisposeAsync().ConfigureAwait(false);
        }
    }
}