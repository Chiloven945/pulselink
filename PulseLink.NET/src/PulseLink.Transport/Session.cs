namespace PulseLink.Transport;

public interface IDeviceSession : IAsyncDisposable
{
    DeviceId DeviceId { get; }
    DeviceKind Kind { get; }
    ConnectionState Connection { get; }
    Task StopAsync(CancellationToken token = default);
}