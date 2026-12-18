using PulseLink;
using PulseLink.Bluetooth;
using PulseLink.Devices;
using PulseLink.Patterns;
using PulseLink.Runtime;
using PulseLink.Testing;
using PulseLink.Transport;
using PulseLink.WebSockets;

using var shutdown = new CancellationTokenSource();
Console.CancelKeyPress += (_, e) =>
{
    e.Cancel = true;
    shutdown.Cancel();
};
var token = shutdown.Token;

try
{
    switch (args)
    {
        case [] or ["mock"]:
        {
            await using var mock = new MockBluetooth();
            await using var session = await CoyoteV3Session.ConnectAsync(
                mock,
                new DeviceId("demo"),
                token: token);
            Console.WriteLine($"Mock battery {session.State.Battery?.Value}%");
            await session.StopAsync(token);
            await session.PlayAsync(
                new PatternBuilder().Append(default, default, 3).Build(),
                token: token);
            Console.WriteLine($"Mock writes {mock.Latest!.Writes.Count}");

            break;
        }

        case ["scan"] or ["probe", _]:
        {
            if (Environment.GetEnvironmentVariable("PULSELINK_HW") != "1")
                throw new InvalidOperationException("Set PULSELINK_HW=1 for hardware access.");

            await using var client = new PulseLinkClient(new BluetoothBackend());
            var devices = await client.ScanAsync(
                DeviceProfiles.CoyoteV3,
                TimeSpan.FromSeconds(5),
                token);
            foreach (var device in devices)
                Console.WriteLine(
                    $"{device.Id.Value} {device.Name ?? "(anonymous candidate)"}");

            if (args.Length == 1)
                break;

            var selected = devices.Single(d => d.Id.Value == args[1]);
            await using var session = await client.ConnectCoyoteV3Async(selected, token: token);

            Console.WriteLine($"Connected, battery {session.State.Battery?.Value}%");
            await session.StopAsync(token);
            Console.WriteLine("Zero acknowledged.");

            break;
        }

        case ["ws", var endpoint]:
        {
            await using var socket = await PulseLinkSocket.ConnectAsync(new Uri(endpoint), token);
            if (Console.IsOutputRedirected)
                throw new InvalidOperationException("Pair in an interactive terminal.");

            Console.WriteLine($"Private pairing address {socket.GetPairingUri()}");
            var app = await socket.WaitForAppAsync(token);
            foreach (var device in await app.GetDevicesAsync(token))
                Console.WriteLine($"{device.SlotId} {device.Name} {device.Type}");

            break;
        }

        default:
        {
            Console.Error.WriteLine("Use mock, scan, probe <device-id> or ws <controller-url>.");
            return 2;
        }
    }
}
catch (OperationCanceledException) when (token.IsCancellationRequested)
{
}

return 0;