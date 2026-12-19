using System.Collections.Concurrent;
using PulseLink.Transport;

namespace PulseLink.Testing;

public sealed class MockBluetooth(params Advertisement[] advertisements) : IBluetoothCentral
{
    public Func<MockGattConnection> Create { get; set; } = () => new MockGattConnection();
    public MockGattConnection? Latest { get; private set; }
    public List<ScanFilter> Scans { get; } = [];

    public Task<IReadOnlyList<Advertisement>> ScanAsync(
        ScanFilter filter,
        TimeSpan duration,
        CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        Scans.Add(filter);
        return Task.FromResult<IReadOnlyList<Advertisement>>(
            [.. advertisements.Where(filter.Matches)]);
    }

    public Task<IGattConnection> ConnectAsync(DeviceId device, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        Latest = Create();
        Latest.DeviceId = device;
        return Task.FromResult<IGattConnection>(Latest);
    }

    public ValueTask DisposeAsync()
    {
        return default;
    }
}

public sealed class MockGattConnection : IGattConnection
{
    private readonly ConcurrentDictionary<
        GattAddress,
        Action<ReadOnlyMemory<byte>>> _handlers =
        new();

    public bool Disposed { get; private set; }
    public bool AutoAck { get; set; } = true;

    public ConcurrentQueue<(
        GattAddress Address,
        byte[] Data,
        bool WithResponse)> Writes { get; } = new();

    public Func<GattAddress, GattProperties> Capabilities { get; set; } = _ =>
        GattProperties.Notify
        | GattProperties.Read
        | GattProperties.Write;

    public Func<byte[], CancellationToken, Task>? OnWrite { get; set; }
    public Func<GattAddress, CancellationToken, Task<byte[]>>? OnRead { get; set; }
    public DeviceId DeviceId { get; internal set; } = new("mock");
    public int? NegotiatedMtu { get; set; } = 23;
    public event Action? Disconnected;

    public GattProperties Properties(GattAddress address)
    {
        return Capabilities(address);
    }

    public Task<byte[]> ReadAsync(GattAddress address, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        if (Disposed) throw new DeviceDisconnectedException();
        return OnRead?.Invoke(address, token) ?? Task.FromResult<byte[]>([80]);
    }

    public async Task WriteAsync(
        GattAddress address,
        ReadOnlyMemory<byte> data,
        bool withResponse,
        CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        if (Disposed)
            throw new DeviceDisconnectedException();

        var bytes = data.ToArray();
        Writes.Enqueue((address, bytes, withResponse));
        if (OnWrite != null)
            await OnWrite(bytes, token).ConfigureAwait(false);

        if (AutoAck && bytes[0] == 0xB0 && bytes[1] >> 4 != 0)
            Notify(
                0xB1,
                (byte)(bytes[1] >> 4),
                bytes[2],
                bytes[3]);
    }

    public Task<IAsyncDisposable> SubscribeAsync(
        GattAddress address,
        Action<ReadOnlyMemory<byte>> notify,
        CancellationToken token)
    {
        _handlers[address] = notify;
        return Task.FromResult<IAsyncDisposable>(
            new Subscription(() => _handlers.TryRemove(address, out _)));
    }

    public ValueTask DisposeAsync()
    {
        Disposed = true;
        _handlers.Clear();
        return default;
    }

    public void Notify(params byte[] data)
    {
        NotifyAt(new GattAddress(0x180C, 0x150B), data);
    }

    public void NotifyAt(GattAddress address, params byte[] data)
    {
        if (_handlers.TryGetValue(address, out var handler))
            handler(data);
    }

    public void Drop()
    {
        Disconnected?.Invoke();
    }

    private sealed class Subscription(Action dispose) : IAsyncDisposable
    {
        public ValueTask DisposeAsync()
        {
            dispose();
            return default;
        }
    }
}