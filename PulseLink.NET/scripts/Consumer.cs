using System.Threading.Tasks;
using PulseLink;
using PulseLink.Patterns;
using PulseLink.Protocol.Coyote.V3;
using PulseLink.Runtime;
using PulseLink.Transport;
using PulseLink.WebSockets;

public static class Consumer
{
    public static async Task Read(IBluetoothCentral central, DeviceId id, PulseLinkSocket controller)
    {
        var settings = new CoyoteV3Options { Safety = SafetyPolicy.ZeroOutput };
        await using var session = await CoyoteV3Session.ConnectAsync(central, id, settings);
        await session.StopAsync();
        await session.PlayAsync(new PatternBuilder().Append(default, default).Build());
        var app = await controller.WaitForAppAsync();
        await app.GetDevicesAsync();
    }
#if NET10_0_OR_GREATER
    public static IBluetoothCentral Create() => new PulseLink.Bluetooth.BluetoothBackend();
#endif
}
