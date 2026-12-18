using System.Diagnostics;
using InTheHand.Bluetooth;
using PulseLink.Transport;

namespace PulseLink.Bluetooth;

internal sealed class Connection(BluetoothDevice device, Action released) : IGattConnection
{
    private readonly Dictionary<GattAddress, GattCharacteristic> _characteristics = [];
    private readonly List<Subscription> _subscriptions = [];
    private readonly SemaphoreSlim _writes = new(1);
    private int _closed;
    public DeviceId DeviceId => new(device.Id);
    public int? NegotiatedMtu => device.Gatt.Mtu > 0 ? device.Gatt.Mtu : null;
    public event Action? Disconnected;

    public GattProperties Properties(GattAddress address)
    {
        if (!_characteristics.TryGetValue(address, out var item))
            return GattProperties.None;

        var p = item.Properties;
        var result = GattProperties.None;

        if (p.HasFlag(GattCharacteristicProperties.Read))
            result |= GattProperties.Read;
        if (p.HasFlag(GattCharacteristicProperties.Write))
            result |= GattProperties.Write;
        if (p.HasFlag(GattCharacteristicProperties.WriteWithoutResponse))
            result |= GattProperties.WriteWithoutResponse;
        if (p.HasFlag(GattCharacteristicProperties.Notify))
            result |= GattProperties.Notify;

        return result;
    }

    public async Task<byte[]> ReadAsync(GattAddress address, CancellationToken token)
    {
        this.Require(address, GattProperties.Read);
        token.ThrowIfCancellationRequested();
        try
        {
            return await _characteristics[address]
                    .ReadValueAsync()
                    .WaitAsync(token)
                    .ConfigureAwait(false)
                ?? throw new TransportException("Missing GATT value.");
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            throw new TransportException("GATT read failed.", e);
        }
    }

    public async Task WriteAsync(
        GattAddress address,
        ReadOnlyMemory<byte> data,
        bool withResponse,
        CancellationToken token)
    {
        this.Require(
            address,
            withResponse
                ? GattProperties.Write
                : GattProperties.WriteWithoutResponse);
        await _writes.WaitAsync(token).ConfigureAwait(false);
        try
        {
            if (_closed != 0)
                throw new DeviceDisconnectedException();

            var item = _characteristics[address];
            var write = withResponse
                ? item.WriteValueWithResponseAsync(data.ToArray())
                : item.WriteValueWithoutResponseAsync(data.ToArray());
            await write.WaitAsync(token).ConfigureAwait(false);
        }
        catch (Exception e)
        {
            device.Gatt.Disconnect();
            if (e is OperationCanceledException) throw;
            throw new TransportException("GATT write failed.", e);
        }
        finally
        {
            _writes.Release();
        }
    }

    public async Task<IAsyncDisposable> SubscribeAsync(
        GattAddress address,
        Action<ReadOnlyMemory<byte>> notify,
        CancellationToken token)
    {
        this.Require(address, GattProperties.Notify);
        var item = _characteristics[address];
        var subscription = new Subscription(item, notify);

        _subscriptions.Add(subscription);
        item.CharacteristicValueChanged += subscription.OnValue;

        try
        {
            await item.StartNotificationsAsync().WaitAsync(token).ConfigureAwait(false);
            return subscription;
        }
        catch (Exception e)
        {
            item.CharacteristicValueChanged -= subscription.OnValue;
            if (e is OperationCanceledException)
                throw;
            throw new TransportException("GATT subscription failed.", e);
        }
    }

    public async ValueTask DisposeAsync()
    {
        if (Interlocked.Exchange(ref _closed, 1) != 0) return;
        device.GattServerDisconnected -= OnDisconnected;
        try
        {
            foreach (var subscription in _subscriptions)
                await subscription.DisposeAsync().ConfigureAwait(false);
        }
        finally
        {
            try
            {
                device.Gatt.Disconnect();
            }
            finally
            {
                released();
            }
        }
    }

    private void OnDisconnected(object? sender, EventArgs e)
    {
        Disconnected?.Invoke();
    }

    internal async Task OpenAsync(CancellationToken token)
    {
        device.GattServerDisconnected += OnDisconnected;
        await device.Gatt.ConnectAsync().WaitAsync(token).ConfigureAwait(false);
        foreach (
            var service in await device
                .Gatt.GetPrimaryServicesAsync()
                .WaitAsync(token)
                .ConfigureAwait(false))
        foreach (
            var item in await service
                .GetCharacteristicsAsync()
                .WaitAsync(token)
                .ConfigureAwait(false))
            _characteristics[new GattAddress(service.Uuid.Value, item.Uuid.Value)] = item;

        if (!device.Gatt.IsConnected)
            throw new DeviceDisconnectedException();
    }

    private sealed class Subscription(
        GattCharacteristic item,
        Action<ReadOnlyMemory<byte>> notify) : IAsyncDisposable
    {
        private int _disposed;

        public async ValueTask DisposeAsync()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0)
                return;

            item.CharacteristicValueChanged -= OnValue;
            try
            {
                await item
                    .StopNotificationsAsync()
                    .WaitAsync(TimeSpan.FromSeconds(1))
                    .ConfigureAwait(false);
            }
            catch (Exception e)
            {
                Trace.TraceWarning("BLE unsubscribe failed: {0}", e.GetType().Name);
            }
        }

        internal void OnValue(object? sender, GattCharacteristicValueChangedEventArgs args)
        {
            if (_disposed == 0 && args.Value != null)
                notify(args.Value);
        }
    }
}