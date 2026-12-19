using PulseLink.Protocol;
using PulseLink.Protocol.Coyote.V2;

namespace PulseLink.Tests;

public sealed partial class Vectors
{
    private static void DeviceVector(string kind, JObject input, JObject expect)
    {
        switch (kind)
        {
            case "v2.intensity":
            {
                var pair = new ChannelPair<CoyoteV2Intensity>(
                    new CoyoteV2Intensity(Number("a")),
                    new CoyoteV2Intensity(Number("b")));
                Check(PwmCodec.Encode(pair));
                Assert.AreEqual(
                    pair,
                    PwmCodec.Decode(Convert.FromHexString((string)expect["hex"]!)));
                break;
            }
            case "v2.pulse":
            {
                var pulse = new PwmPulse(Number("x"), Number("y"), Number("z"));
                Check(pulse.Encode());
                Assert.AreEqual(
                    pulse,
                    PwmPulse.Decode(Convert.FromHexString((string)expect["hex"]!)));
                break;
            }
            case "v2.intensity.decode":
            {
                PwmCodec.Decode(Packet());
                break;
            }
            case "v2.pulse.decode":
            {
                PwmPulse.Decode(Packet());
                break;
            }
            case "paw.none":
            {
                Check(TriggerConfiguration.None((byte)input["color"]!).Encode());
                break;
            }
            case "paw.raw":
            {
                Check(TriggerConfiguration.Sensor((byte)input["color"]!).Encode());
                break;
            }
            case "paw.info":
            {
                var info = (PawPrintsMessage.Info)PawPrintsMessage.Decode(Packet());
                Assert.AreEqual(
                    new PawPrintsMessage.Info(
                        Field("color"),
                        Field("type"),
                        new BatteryLevel(Field("battery"))),
                    info);
                break;
            }
            case "paw.activated":
            {
                Assert.AreEqual(
                    PawPrintsMessage.Decode(Packet()),
                    new PawPrintsMessage.Activated(
                        Field("color"),
                        Field("event"),
                        Field("parameter")));
                break;
            }
            case "paw.sensor":
            {
                var sensor = (PawPrintsMessage.Sensor)PawPrintsMessage.Decode(Packet());
                Assert.AreEqual(
                    new PawPrintsMessage.Sensor(
                        Field("color"),
                        Field("sequence"),
                        Field("button"),
                        Field("acceleration"),
                        (sbyte)expect["x"]!,
                        (sbyte)expect["y"]!,
                        (sbyte)expect["z"]!,
                        Field("voltage")),
                    sensor);
                break;
            }
            case "paw.angles":
            {
                var angles = (PawPrintsMessage.Angles)PawPrintsMessage.Decode(Packet());
                Assert.AreSequenceEqual(
                    [.. expect["degrees"]!.Values<int>()],
                    [
                        angles.X.Item1,
                        angles.X.Item2,
                        angles.Y.Item1,
                        angles.Y.Item2,
                        angles.Z.Item1,
                        angles.Z.Item2
                    ]);
                break;
            }
            case "civet.report":
            {
                Check(CivetCodec.Report((bool)input["enabled"]!, (byte)input["color"]!));
                break;
            }
            case "civet.pressure":
            {
                var report = CivetCodec.Decode(Packet());
                Assert.AreEqual(Field("color"), report.Color);
                Assert.AreEqual((short)expect["centi_kpa"]!, report.Pressure.CentiKpa);
                break;
            }
            case "opossum.vibrate":
            {
                Check(OpossumCodec.Vibrate(Samples("a"), Samples("b")));
                break;
            }
            case "opossum.display":
            {
                Check(OpossumCodec.Display(new Intensity(Number("a")), new Intensity(Number("b"))));
                break;
            }
            case "opossum.buttons":
            {
                var buttons = OpossumCodec.DecodeButtons(Packet());
                Assert.AreEqual(
                    new ButtonReport(Field("sequence"), (ushort)expect["buttons"]!),
                    buttons);
                break;
            }
            case "opossum.intensity":
            {
                var intensity = OpossumCodec.DecodeIntensity(Packet());
                Assert.AreEqual(Field("a"), intensity.A.Value);
                Assert.AreEqual(Field("b"), intensity.B.Value);
                break;
            }
            default:
            {
                Assert.Fail(kind);
                break;
            }
        }

        return;

        byte[] Packet()
        {
            return Convert.FromHexString((string)input["hex"]!);
        }

        void Check(byte[] bytes)
        {
            Assert.AreEqual((string?)expect["hex"], Convert.ToHexString(bytes));
        }

        int Number(string key)
        {
            return (int)input[key]!;
        }

        byte Field(string key)
        {
            return (byte)expect[key]!;
        }

        Vibration Samples(string key)
        {
            var samples = input[key]!.Values<int>().Select(n => new PulseAmplitude(n)).ToArray();
            return new Vibration(samples[0], samples[1], samples[2], samples[3]);
        }
    }
}