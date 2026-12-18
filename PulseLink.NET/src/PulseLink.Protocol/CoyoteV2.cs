namespace PulseLink.Protocol.Coyote.V2;

public static class PwmCodec
{
    internal static byte[] Pack(int raw)
    {
        return [(byte)raw, (byte)(raw >> 8), (byte)(raw >> 16)];
    }

    internal static int Unpack(ReadOnlySpan<byte> data)
    {
        return data.Length == 3
            ? data[0] | (data[1] << 8) | (data[2] << 16)
            : throw new ProtocolException("PWM requires three bytes.");
    }

    public static byte[] Encode(ChannelPair<CoyoteV2Intensity> intensity)
    {
        return Pack((intensity.A.Value << 11) | intensity.B.Value);
    }

    public static ChannelPair<CoyoteV2Intensity> Decode(ReadOnlySpan<byte> data)
    {
        var raw = Unpack(data);
        return new ChannelPair<CoyoteV2Intensity>(
            new CoyoteV2Intensity((raw >> 11) & 2047),
            new CoyoteV2Intensity(raw & 2047));
    }
}

public readonly record struct PwmPulse
{
    public PwmPulse(int x, int y, int z)
    {
        if (x is < 0 or > 31) throw new ArgumentOutOfRangeException(nameof(x));
        if (y is < 0 or > 1023) throw new ArgumentOutOfRangeException(nameof(y));
        if (z is < 0 or > 31) throw new ArgumentOutOfRangeException(nameof(z));
        (X, Y, Z) = (x, y, z);
    }

    public int X { get; }
    public int Y { get; }
    public int Z { get; }

    public static PwmPulse FromInterval(PulseInterval interval, int width = 20)
    {
        var x = Math.Max(1, (int)(Math.Sqrt(interval.Milliseconds / 1000d) * 15));
        return new PwmPulse(x, interval.Milliseconds - x, width);
    }

    public PulseInterval ToInterval()
    {
        return new PulseInterval(X + Y);
    }

    public byte[] Encode()
    {
        return PwmCodec.Pack(X | (Y << 5) | (Z << 15));
    }

    public static PwmPulse Decode(ReadOnlySpan<byte> data)
    {
        var raw = PwmCodec.Unpack(data);
        return new PwmPulse(raw & 31, (raw >> 5) & 1023, (raw >> 15) & 31);
    }
}