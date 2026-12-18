using PulseLink.Patterns;

namespace PulseLink.Protocol.Coyote.V3;

public static class FrequencyCodec
{
    public static byte Encode(PulseInterval interval)
    {
        return (byte)(interval.Milliseconds switch
        {
            <= 100 => interval.Milliseconds,
            <= 600 => (interval.Milliseconds - 100) / 5 + 100,
            _ => (interval.Milliseconds - 600) / 10 + 200
        });
    }

    public static PulseInterval Decode(int wire)
    {
        return new PulseInterval(
            wire switch
            {
                < 10 or > 240 => throw new ProtocolException("Invalid pulse interval."),
                <= 100 => wire,
                <= 200 => 100 + (wire - 100) * 5,
                _ => 600 + (wire - 200) * 10
            });
    }
}

public static class BatteryCodec
{
    public static BatteryLevel Decode(ReadOnlySpan<byte> data)
    {
        return data is [<= 100]
            ? new BatteryLevel(data[0])
            : throw new ProtocolException("Invalid battery notification.");
    }
}

public enum IntensityMode
{
    Keep,
    Increase,
    Decrease,
    Set
}

public readonly record struct IntensityOperation(IntensityMode Mode, Intensity Value)
{
    internal int Bits =>
        Mode switch
        {
            IntensityMode.Keep when Value.Value == 0
                => 0,
            IntensityMode.Increase or IntensityMode.Decrease or IntensityMode.Set
                => (int)Mode,
            _
                => throw new ArgumentException("Invalid intensity operation.")
        };

    public static IntensityOperation Set(Intensity value)
    {
        return new IntensityOperation(IntensityMode.Set, value);
    }

    public static IntensityOperation Adjust(IntensityDelta delta)
    {
        return new IntensityOperation(
            delta.Value < 0 ? IntensityMode.Decrease : IntensityMode.Increase,
            new Intensity(Math.Abs(delta.Value)));
    }
}

public static class WaveformCodec
{
    public static void Write(WaveformFrame frame, Span<byte> output)
    {
        var bytes = output[..8];
        if (!frame.IsActive)
        {
            bytes.Clear();
            bytes[7] = 101;
            return;
        }

        for (var i = 0; i < 4; i++)
        {
            bytes[i] = FrequencyCodec.Encode(frame[i].Interval);
            bytes[i + 4] = frame[i].Amplitude.Value;
        }
    }
}

public readonly record struct B0Command(
    int Sequence,
    IntensityOperation A,
    IntensityOperation B,
    PatternFrame Frame = default)
{
    public const int Size = 20;

    public void WriteTo(Span<byte> data)
    {
        if (Sequence is < 0 or > 15)
            throw new ArgumentOutOfRangeException(nameof(Sequence));
        if (data.Length < Size)
            throw new ArgumentException("B0 requires 20 bytes.", nameof(data));

        data[0] = 0xB0;
        data[1] = (byte)((Sequence << 4) | (A.Bits << 2) | B.Bits);
        data[2] = A.Value.Value;
        data[3] = B.Value.Value;

        WaveformCodec.Write(Frame.A, data[4..]);
        WaveformCodec.Write(Frame.B, data[12..]);
    }

    public byte[] Encode()
    {
        var result = new byte[Size];
        WriteTo(result);
        return result;
    }
}

public readonly record struct B1Response(
    byte Sequence,
    ChannelPair<Intensity> Actual)
{
    public static bool TryDecode(ReadOnlySpan<byte> data, out B1Response response)
    {
        response = default;
        if (data is not [0xB1, <= 15, <= 200, <= 200])
            return false;

        response = new B1Response(
            data[1],
            new ChannelPair<Intensity>(new Intensity(data[2]), new Intensity(data[3])));
        return true;
    }

    public static B1Response Decode(ReadOnlySpan<byte> data)
    {
        return TryDecode(data, out var response)
            ? response
            : throw new ProtocolException("Invalid B1 response.");
    }
}

public sealed record BfCommand(
    ChannelPair<Intensity> SoftLimits,
    byte FrequencyA = 128,
    byte FrequencyB = 128,
    byte BalanceA = 128,
    byte BalanceB = 128)
{
    public byte[] Encode()
    {
        return
        [
            0xBF,
            SoftLimits.A.Value,
            SoftLimits.B.Value,
            FrequencyA,
            FrequencyB,
            BalanceA,
            BalanceB
        ];
    }
}