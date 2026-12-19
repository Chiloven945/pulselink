namespace PulseLink.Transport;

public readonly record struct DeviceId(string Value);

public sealed record Advertisement(
    DeviceId Id,
    string? Name,
    IReadOnlyList<Guid> Services);

public sealed record ScanFilter(string? NamePrefix = null, Guid? Service = null)
{
    public bool Matches(Advertisement device)
    {
        return (NamePrefix is null
                || device.Name?.StartsWith(NamePrefix, StringComparison.Ordinal) == true)
            && (Service is null || device.Services.Contains(Service.Value));
    }
}

/// <summary>
/// Optional live discovery. Throw NotSupportedException when the radio only supports
/// batch scans.
/// </summary>
public interface IAdvertisementSource
{
    IAsyncEnumerable<Advertisement> WatchAdvertisementsAsync(CancellationToken token);
}

public interface IBluetoothCentral : IAsyncDisposable
{
    Task<IReadOnlyList<Advertisement>> ScanAsync(
        ScanFilter filter,
        TimeSpan duration,
        CancellationToken token);

    Task<IGattConnection> ConnectAsync(DeviceId device, CancellationToken token);
}

[Flags]
public enum GattProperties
{
    None = 0,
    Read = 1,
    Write = 2,
    WriteWithoutResponse = 4,
    Notify = 8
}

public readonly record struct GattAddress(Guid Service, Guid Characteristic)
{
    public GattAddress(ushort service, ushort characteristic) : this(
        Expand(service),
        Expand(characteristic))
    {
    }

    public static Guid Expand(ushort id)
    {
        return new Guid(id, 0, 0x1000, 0x80, 0, 0, 0x80, 0x5F, 0x9B, 0x34, 0xFB);
    }
}

/// <summary>
/// One discovered GATT link. Keep notification buffers alive through the callback and
/// serialize writes per link.
/// </summary>
public interface IGattConnection : IAsyncDisposable
{
    DeviceId DeviceId { get; }
    int? NegotiatedMtu { get; }
    event Action? Disconnected;
    GattProperties Properties(GattAddress address);
    Task<byte[]> ReadAsync(GattAddress address, CancellationToken token);

    Task WriteAsync(
        GattAddress address,
        ReadOnlyMemory<byte> data,
        bool withResponse,
        CancellationToken token);

    Task<IAsyncDisposable> SubscribeAsync(
        GattAddress address,
        Action<ReadOnlyMemory<byte>> notify,
        CancellationToken token);
}

public static class GattExtensions
{
    extension(IGattConnection link)
    {
        public void Require(
            GattAddress address,
            GattProperties properties)
        {
            if ((link.Properties(address) & properties) == 0)
                throw new TransportException($"Missing {properties} on {address.Characteristic}.");
        }

        public Task SendAsync(
            GattAddress address,
            ReadOnlyMemory<byte> data,
            CancellationToken token)
        {
            token.ThrowIfCancellationRequested();
            link.Require(address, GattProperties.Write | GattProperties.WriteWithoutResponse);
            var withResponse =
                (link.Properties(address) & GattProperties.WriteWithoutResponse) == 0;
            return link.WriteAsync(address, data, withResponse, token);
        }
    }
}