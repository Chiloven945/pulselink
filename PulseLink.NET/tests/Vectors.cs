namespace PulseLink.Tests;

[TestClass]
public sealed partial class Vectors
{
    public static IEnumerable<object[]> Cases()
    {
        var root = Path.Combine(AppContext.BaseDirectory, "vectors");
        foreach (var file in Directory.EnumerateFiles(root, "*.json", SearchOption.AllDirectories))
        {
            var suite = JObject.Parse(File.ReadAllText(file));
            if ((int)suite["version"]! != 1) throw new FormatException(file);
            foreach (var item in suite["cases"]!)
                yield return
                    [$"{Path.GetFileNameWithoutExtension(file)}/{item["id"]}", item.ToString()];
        }
    }

    [TestMethod]
    [DynamicData(nameof(Cases))]
    public void Shared(string id, string json)
    {
        var test = JObject.Parse(json);
        var kind = (string)test["kind"]!;
        var input = (JObject)test["input"]!;
        var expect = (JObject)test["expect"]!;

        if ((bool?)expect["error"] == true || (bool?)expect["valid"] == false)
            Assert.ThrowsExactly<ProtocolException>(Run, id);
        else
            Run();
        return;

        void Run()
        {
            switch (kind)
            {
                case var _ when kind.StartsWith("v2.", StringComparison.Ordinal)
                    || kind.StartsWith("paw.", StringComparison.Ordinal)
                    || kind.StartsWith("civet.", StringComparison.Ordinal)
                    || kind.StartsWith("opossum.", StringComparison.Ordinal):
                {
                    DeviceVector(kind, input, expect);
                    break;
                }
                case "frequency.encode":
                {
                    Assert.AreEqual(
                        (int)expect["wire"]!,
                        FrequencyCodec.Encode(new PulseInterval((int)input["interval_ms"]!)));
                    break;
                }
                case "frequency.decode":
                {
                    Assert.AreEqual(
                        (int?)expect["interval_ms"],
                        FrequencyCodec.Decode((int)input["wire"]!).Milliseconds);
                    break;
                }
                case "battery.decode":
                {
                    var battery = BatteryCodec.Decode(Convert.FromHexString((string)input["hex"]!));
                    Assert.AreEqual((int?)expect["level"], battery.Value);
                    break;
                }
                case "b1.decode":
                {
                    var ack = B1Response.Decode(Convert.FromHexString((string)input["hex"]!));
                    Assert.AreEqual((int?)expect["sequence"], ack.Sequence);
                    Assert.AreEqual((int?)expect["a"], ack.Actual.A.Value);
                    Assert.AreEqual((int?)expect["b"], ack.Actual.B.Value);
                    break;
                }
                case "bf.encode":
                {
                    var settings = new BfCommand(
                        new ChannelPair<Intensity>(
                            new Intensity((int)input["soft_limit_a"]!),
                            new Intensity((int)input["soft_limit_b"]!)),
                        (byte)input["frequency_balance_a"]!,
                        (byte)input["frequency_balance_b"]!,
                        (byte)input["intensity_balance_a"]!,
                        (byte)input["intensity_balance_b"]!);
                    Assert.AreEqual((string?)expect["hex"], Convert.ToHexString(settings.Encode()));
                    break;
                }
                case "b0.encode":
                {
                    var command = new B0Command(
                        (int)input["sequence"]!,
                        Op(input["intensity_a"]!),
                        Op(input["intensity_b"]!),
                        new PatternFrame(Wave(input["waveform_a"]!), Wave(input["waveform_b"]!)));
                    Assert.AreEqual((string?)expect["hex"], Convert.ToHexString(command.Encode()));
                    break;
                }
                default:
                {
                    SocketVector(kind, input, expect);
                    break;
                }
            }
        }
    }

    private static IntensityOperation Op(JToken obj)
    {
        return new IntensityOperation(
            Enum.Parse<IntensityMode>((string)obj["op"]!, true),
            new Intensity((int?)obj["value"] ?? 0));
    }

    private static WaveformFrame Wave(JToken obj)
    {
        return (string?)obj["kind"] == "silent"
            ? default
            : new WaveformFrame(Sample(0), Sample(1), Sample(2), Sample(3));

        PulseSample Sample(int i)
        {
            return new PulseSample(
                new PulseInterval((int)obj["frequencies"]![i]!),
                new PulseAmplitude((int)obj["intensities"]![i]!));
        }
    }
}