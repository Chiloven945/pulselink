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
        case ["profile", var duration]
            when int.TryParse(duration, out var seconds) && seconds is >= 1 and <= 3600:
        {
            await PlaybackProfile.RunAsync(seconds, token);
            break;
        }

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

        case ["watch"] or ["scan"] or ["probe", _]:
        {
            if (Environment.GetEnvironmentVariable("PULSELINK_HW") != "1")
                throw new InvalidOperationException("Set PULSELINK_HW=1 for hardware access.");

            await using var client = new PulseLinkClient(new BluetoothBackend());
            if (args[0] == "watch")
            {
                Console.WriteLine(
                    $"Watching V3 advertisements on {Environment.OSVersion}. Press Ctrl+C to stop.");
                await foreach (var item in client.WatchAsync(DeviceProfiles.CoyoteV3, token))
                    Console.WriteLine($"{item.Id.Value} {item.Name ?? "(anonymous candidate)"}");
                break;
            }

            if (args[0] == "scan")
            {
                var devices = await client.ScanAsync(
                    DeviceProfiles.CoyoteV3,
                    TimeSpan.FromSeconds(5),
                    token);
                foreach (var device in devices)
                    Console.WriteLine(
                        $"{device.Id.Value} {device.Name ?? "(anonymous candidate)"}");
                break;
            }

            DiscoveredDevice? selected = null;
            using var search = CancellationTokenSource.CreateLinkedTokenSource(token);
            search.CancelAfter(TimeSpan.FromSeconds(10));
            try
            {
                await foreach (var item in client.WatchAsync(DeviceProfiles.CoyoteV3, search.Token))
                {
                    if (item.Id.Value != args[1]) continue;
                    selected = item;
                    break;
                }
            }
            catch (OperationCanceledException) when (
                !token.IsCancellationRequested && search.IsCancellationRequested)
            {
            }

            if (selected == null)
            {
                Console.Error.WriteLine("The selected device was not found.");
                return 1;
            }

            Console.WriteLine("Writing persistent zero BF soft limits to the selected V3.");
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
            Console.Error.WriteLine(
                "Use mock, profile <seconds>, watch, scan, probe <device-id> or ws <controller-url>.");
            return 2;
        }
    }
}
catch (TransportException error)
{
    Console.Error.WriteLine($"{error.Message} Check radio availability and OS permissions.");
    return 1;
}
catch (OperationCanceledException) when (token.IsCancellationRequested)
{
}

return 0;