using System.Collections.Concurrent;
using System.Runtime.CompilerServices;
using System.Threading.Channels;
using InTheHand.Bluetooth;
using PulseLink.Transport;
using Radio = InTheHand.Bluetooth.Bluetooth;

namespace PulseLink.Bluetooth;

public sealed class BluetoothBackend : IBluetoothCentral, IAdvertisementSource
{
    private readonly ConcurrentDictionary<DeviceId, Connection> _connected = new();
    private readonly ConcurrentDictionary<DeviceId, BluetoothDevice> _devices = new();
    private readonly SemaphoreSlim _scanning = new(1);
    private readonly CancellationTokenSource _shutdown = new();
    private bool _disposed;

    public async IAsyncEnumerable<Advertisement> WatchAdvertisementsAsync(
        [EnumeratorCancellation] CancellationToken token)
    {
        using var lifetime =
            CancellationTokenSource.CreateLinkedTokenSource(token, _shutdown.Token);
        var packets = System.Threading.Channels.Channel.CreateBounded<Advertisement>(
            new BoundedChannelOptions(256)
            {
                FullMode = BoundedChannelFullMode.DropOldest
            });
        var scan = ProduceAsync(lifetime.Token);
        try
        {
            await foreach (var item in packets
                               .Reader.ReadAllAsync(lifetime.Token)
                               .ConfigureAwait(false))
            {
                lifetime.Token.ThrowIfCancellationRequested();
                yield return item;
            }
        }
        finally
        {
            await lifetime.CancelAsync().ConfigureAwait(false);
            await scan.ConfigureAwait(false);
        }

        yield break;

        async Task ProduceAsync(CancellationToken cancellation)
        {
            try
            {
                await _scanning.WaitAsync(cancellation).ConfigureAwait(false);
                try
                {
                    if (!await Radio
                            .GetAvailabilityAsync()
                            .WaitAsync(cancellation)
                            .ConfigureAwait(false))
                        throw new TransportException("No Bluetooth adapter is available.");
                    await ListenAsync(
                            new ScanFilter(),
                            Timeout.InfiniteTimeSpan,
                            item => packets.Writer.TryWrite(item),
                            cancellation)
                        .ConfigureAwait(false);
                }
                finally
                {
                    _scanning.Release();
                }
            }
            catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
            {
            }
            catch (Exception error) when (error is NotSupportedException or NotImplementedException)
            {
                packets.Writer.TryComplete(
                    new NotSupportedException("Live discovery unavailable.", error));
            }
            catch (Exception error)
            {
                packets.Writer.TryComplete(new TransportException("Bluetooth scan failed.", error));
            }
            finally
            {
                packets.Writer.TryComplete();
            }
        }
    }

    public async Task<IReadOnlyList<Advertisement>> ScanAsync(
        ScanFilter filter,
        TimeSpan duration,
        CancellationToken token = default)
    {
        ArgumentOutOfRangeException.ThrowIfLessThanOrEqual(duration, TimeSpan.Zero);
        await _scanning.WaitAsync(token).ConfigureAwait(false);
        try
        {
            ObjectDisposedException.ThrowIf(_disposed, this);

            if (!await Radio.GetAvailabilityAsync().WaitAsync(token).ConfigureAwait(false))
                throw new TransportException("No Bluetooth adapter is available.");

            if (filter.Service != null)
                return await ScanServicesAsync(filter, duration, token).ConfigureAwait(false);

            var options = new RequestDeviceOptions
            {
                Timeout = duration
            };
            if (filter.NamePrefix == null)
            {
                options.AcceptAllDevices = true;
            }
            else
            {
                var native = new BluetoothLEScanFilter();
                if (filter.NamePrefix != null) native.NamePrefix = filter.NamePrefix;
                options.Filters.Add(native);
            }

            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
            timeout.CancelAfter(duration + TimeSpan.FromSeconds(1));
            var found =
                await Radio.ScanForDevicesAsync(options, timeout.Token).ConfigureAwait(false);
            token.ThrowIfCancellationRequested();
            var result = new List<Advertisement>();
            foreach (var device in found)
            {
                var id = new DeviceId(device.Id);
                _devices[id] = device;
                var item = new Advertisement(id, device.Name, []);
                if (filter.Matches(item)) result.Add(item);
            }

            return result;
        }
        catch (Exception e) when (
            e is not (OperationCanceledException
                or TransportException
                or ObjectDisposedException))
        {
            throw new TransportException("Bluetooth scan failed.", e);
        }
        finally
        {
            _scanning.Release();
        }
    }

    public async Task<IGattConnection> ConnectAsync(DeviceId id, CancellationToken token = default)
    {
        ObjectDisposedException.ThrowIf(_disposed, this);
        if (!_devices.TryGetValue(id, out var device))
            throw new TransportException("Scan for the device before connecting.");

        token.ThrowIfCancellationRequested();
        var link = new Connection(device, () => _connected.TryRemove(id, out _));
        if (!_connected.TryAdd(id, link))
            throw new TransportException("This device already has a session.");

        try
        {
            await link.OpenAsync(token).ConfigureAwait(false);
            return link;
        }
        catch (Exception e)
        {
            await link.DisposeAsync().ConfigureAwait(false);
            if (e is OperationCanceledException) throw;
            throw new TransportException("GATT discovery failed.", e);
        }
    }

    public async ValueTask DisposeAsync()
    {
        await _shutdown.CancelAsync().ConfigureAwait(false);
        await _scanning.WaitAsync().ConfigureAwait(false);
        try
        {
            _disposed = true;
            foreach (var link in _connected.Values) await link.DisposeAsync().ConfigureAwait(false);
            foreach (var device in _devices.Values) device.Dispose();
            _devices.Clear();
        }
        finally
        {
            _scanning.Release();
        }
    }

    private async Task ListenAsync(
        ScanFilter filter,
        TimeSpan duration,
        Action<Advertisement> receive,
        CancellationToken token)
    {
        Radio.AdvertisementReceived += OnAdvertisement;
        try
        {
            var scan = await Radio
                .RequestLEScanAsync(
                    new BluetoothLEScanOptions
                    {
                        AcceptAllAdvertisements = true
                    })
                .ConfigureAwait(false);
            if (scan == null)
                throw new NotSupportedException("Advertisement scanning unavailable.");
            try
            {
                await Task.Delay(duration, token).ConfigureAwait(false);
            }
            finally
            {
                scan.Stop();
            }
        }
        finally
        {
            Radio.AdvertisementReceived -= OnAdvertisement;
        }

        return;

        void OnAdvertisement(object? sender, BluetoothAdvertisingEvent packet)
        {
            if (packet.Device == null) return;
            var id = new DeviceId(packet.Device.Id);
            var services = packet.Uuids?.Select(uuid => uuid.Value).ToArray() ?? [];
            var item = new Advertisement(id, packet.Name ?? packet.Device.Name, services);
            if (!filter.Matches(item)) return;
            _devices[id] = packet.Device;
            receive(item);
        }
    }

    private async Task<IReadOnlyList<Advertisement>> ScanServicesAsync(
        ScanFilter filter,
        TimeSpan duration,
        CancellationToken token)
    {
        var results = new ConcurrentDictionary<DeviceId, Advertisement>();
        try
        {
            await ListenAsync(filter, duration, item => results[item.Id] = item, token)
                .ConfigureAwait(false);
            return [.. results.Values];
        }
        catch (Exception error) when (error is NotSupportedException or NotImplementedException)
        {
            var native = new BluetoothLEScanFilter();
            native.Services.Add(BluetoothUuid.FromGuid(filter.Service!.Value));
            var options = new RequestDeviceOptions
            {
                Timeout = duration,
                Filters =
                {
                    native
                }
            };
            foreach (
                var match in await Radio
                    .ScanForDevicesAsync(options, token)
                    .ConfigureAwait(false))
            {
                var id = new DeviceId(match.Id);
                _devices[id] = match;
                var item = new Advertisement(id, match.Name, [filter.Service.Value]);
                if (filter.Matches(item)) results[id] = item;
            }

            return [.. results.Values];
        }
    }
}