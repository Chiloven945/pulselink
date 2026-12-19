using PulseLink.Protocol;
using PulseLink.Protocol.Coyote.V2;
using PulseLink.Testing;

namespace PulseLink.Tests;

[TestClass]
public sealed class GattScenarioTests
{
    public TestContext TestContext { get; set; }

    [TestMethod]
    public async Task GattScenarios()
    {
        var token = TestContext.CancellationToken;
        var path = Environment.GetEnvironmentVariable("PULSELINK_SCENARIOS")
            ?? Path.Combine(AppContext.BaseDirectory, "scenarios", "gatt.json");
        var scenarios = JArray.Parse(await File.ReadAllTextAsync(path, token));
        Assert.IsNotEmpty(scenarios);
        foreach (var item in scenarios)
        {
            var name = item.Value<string>("name")!;
            var device = DeviceProfiles.Identify(new Advertisement(new DeviceId(name), name, []))!;
            var link = new MockGattConnection();
            if (device.Kind == DeviceKind.CoyoteV3)
            {
                await ReplayV3Async(link, item["steps"]!, token);
                continue;
            }
            await using var session = await DeviceSession.ConnectAsync(link, device.Kind, token);
            var offset = 0;
            foreach (var step in item["steps"]!)
            {
                var op = step.Value<string>("op")!;
                await ExecuteAsync(session, op, step["args"]?.ToObject<int[]>() ?? [], token);
                offset = CheckWrites(link, offset, device.Profile.Service, step, name);
            }
            Assert.IsTrue(link.Disposed, name);
        }
    }

    private static int CheckWrites(MockGattConnection link, int offset, Guid service, JToken step, string name)
    {
        var writes = link.Writes.Skip(offset).ToArray();
        foreach (var write in writes)
            Assert.AreEqual(service, write.Address.Service);
        var actual = writes.Select(w =>
            $"{w.Address.Characteristic.ToString("N")[4..8].ToUpperInvariant()}:{Convert.ToHexString(w.Data)}");
        Assert.AreSequenceEqual(step["writes"]!.ToObject<string[]>()!, actual, $"{name} {step["op"]}");
        return offset + writes.Length;
    }

    private static async Task ReplayV3Async(MockGattConnection link, JToken steps, CancellationToken token)
    {
        await using var central = new MockBluetooth { Create = () => link };
        var limits = new ChannelPair<Intensity>(new Intensity(20), new Intensity(20));
        var options = new CoyoteV3Options { Safety = new SafetyPolicy(limits), Settings = new BfCommand(limits) };
        await using var session = await CoyoteV3Session.ConnectAsync(central, link.DeviceId, options, token: token);
        var offset = 0;
        foreach (var step in steps)
        {
            var value = step["args"]?.First?.Value<int>() ?? 0;
            var reply = step.Value<string>("reply");
            link.AutoAck = reply == null;
            link.OnWrite = reply == null ? null : (_, _) =>
            {
                link.Notify(Convert.FromHexString(reply));
                return Task.CompletedTask;
            };
            switch (step.Value<string>("op"))
            {
                case "connected": break;
                case "limit-b": await session.SetSoftLimitAsync(Channel.B, new Intensity(value), token); break;
                case "intensity-a": await session.SetIntensityAsync(Channel.A, new Intensity(value), token); break;
                case "increase-a": await session.AdjustIntensityAsync(Channel.A, new IntensityDelta(value), token); break;
                case "stop": await session.StopAsync(token); break;
                default: throw new InvalidOperationException(step.ToString());
            }
            link.OnWrite = null;
            link.AutoAck = true;
            offset = CheckWrites(link, offset, DeviceProfiles.CoyoteV3.Service, step, "V3");
            if (reply != null)
                Assert.AreEqual(Convert.FromHexString(reply)[2], session.State.Actual!.Value.A.Value);
        }
    }

    private static Task ExecuteAsync(DeviceSession session, string op, int[] args, CancellationToken token)
    {
        var channel = op.EndsWith("-a", StringComparison.Ordinal) ? Channel.A : Channel.B;
        byte Arg(int index) => checked((byte)args[index]);

        return (session, op) switch
        {
            (_, "shutdown") => session.DisposeAsync().AsTask(),
            (CoyoteV2Session v2, "intensity-a" or "intensity-b") =>
                v2.SetChannelIntensityAsync(channel, new CoyoteV2Intensity(args[0]), token),
            (CoyoteV2Session v2, "pulse-a" or "pulse-b") =>
                v2.PulseAsync(channel, new PwmPulse(args[0], args[1], args[2]), token),
            (OpossumSession motor, "indicator") => motor.SetIndicatorAsync(Arg(0), true, token),
            (OpossumSession motor, "intensity-a" or "intensity-b") =>
                motor.SetChannelIntensityAsync(channel, new Intensity(Arg(0)), token),
            (OpossumSession motor, "pulse-a" or "pulse-b") =>
                motor.VibrateChannelAsync(channel, new Vibration(
                    new PulseAmplitude(Arg(0)), new PulseAmplitude(Arg(1)),
                    new PulseAmplitude(Arg(2)), new PulseAmplitude(Arg(3))), token),
            (CivetSession civet, "report") => civet.ReportAsync(true, Arg(0), token),
            (CivetSession civet, "orientation") => civet.ConfigureAsync(false, Arg(0), token),
            (CivetSession civet, "reset") => civet.ConfigureAsync(true, token: token),
            (PawPrintsSession, "connected") => Task.CompletedTask,
            (PawPrintsSession paw, "sensor") => paw.ConfigureAsync(TriggerConfiguration.Sensor(Arg(0)), token),
            (PawPrintsSession paw, "light") => paw.SetLightAsync(Arg(0), token),
            (PawPrintsSession paw, "flash") => paw.FlashAsync(Arg(0), Arg(1), Arg(2), token),
            (PawPrintsSession paw, "angles") => paw.DetectAnglesAsync(token),
            (PawPrintsSession paw, "reset") => paw.ResetParameterAsync(token),
            _ => throw new InvalidOperationException($"{session.Kind} {op}")
        };
    }

    [TestMethod]
    public async Task FailedIntensityStopStillClearsBothPulses()
    {
        var link = new MockGattConnection();
        var session = await DeviceSession.ConnectAsync(link, DeviceKind.CoyoteV2, TestContext.CancellationToken);
        link.OnWrite = (_, _) => link.Writes.Count == 1
            ? Task.FromException(new TransportException("Write failed"))
            : Task.CompletedTask;
        await session.DisposeAsync();
        Assert.IsTrue(link.Disposed);
        Assert.AreSequenceEqual(
            new[] { new GattAddress(0x180B, 0x1505), new GattAddress(0x180B, 0x1506) },
            link.Writes.Skip(1).Select(w => w.Address));
    }
}
