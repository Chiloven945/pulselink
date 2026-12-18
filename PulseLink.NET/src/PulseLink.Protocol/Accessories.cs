using System.Buffers.Binary;

namespace PulseLink.Protocol;

public readonly record struct PressureReport(
    byte Color,
    Pressure Pressure);

public static class CivetCodec
{
    public static byte[] Report(bool enabled, byte color = 0)
    {
        var data = new byte[17];
        data[0] = 0x50;
        data[1] = color;
        if (enabled) data[2] = 0xD0;
        return data;
    }

    public static byte[] Configure(bool reset, byte? orientation = null)
    {
        if (orientation is not (null or 1 or 3))
            throw new ArgumentOutOfRangeException(nameof(orientation));

        var data = new byte[13];
        data[0] = 0x66;
        data[10] = orientation ?? 0;
        if (reset) data[12] = 2;
        return data;
    }

    public static PressureReport Decode(ReadOnlySpan<byte> data)
    {
        return data.Length == 17 && data[0] == 0xD0
            ? new PressureReport(
                data[1],
                new Pressure(BinaryPrimitives.ReadInt16LittleEndian(data[8..])))
            : throw new ProtocolException("Invalid pressure notification.");
    }
}

public readonly record struct Vibration(
    PulseAmplitude First,
    PulseAmplitude Second,
    PulseAmplitude Third,
    PulseAmplitude Fourth)
{
    internal void WriteTo(Span<byte> data)
    {
        data[0] = First.Value;
        data[1] = Second.Value;
        data[2] = Third.Value;
        data[3] = Fourth.Value;
    }
}

public readonly record struct ButtonReport(
    byte Sequence,
    ushort Buttons);

public static class OpossumCodec
{
    public static byte[] Indicator(byte color, bool buttons)
    {
        return [0x50, color, buttons ? (byte)1 : (byte)0];
    }

    public static byte[] Vibrate(Vibration a, Vibration b)
    {
        var data = new byte[20];
        data[0] = 0xB0;
        a.WriteTo(data.AsSpan(8));
        b.WriteTo(data.AsSpan(16));
        return data;
    }

    public static byte[] SetIntensity(Intensity? a, Intensity? b)
    {
        return
        [
            0xB3,
            a?.Value ?? 0xFF,
            b?.Value ?? 0xFF
        ];
    }

    public static byte[] Display(Intensity a, Intensity b)
    {
        var data = new byte[24];
        data.AsSpan(1, 19).Fill(0xFF);
        data[0] = 0xB2;
        data[3] = 0;
        data[20] = 8;
        data[21] = 9;
        data[22] = a.Value;
        data[23] = b.Value;
        return data;
    }

    public static ChannelPair<Intensity> DecodeIntensity(ReadOnlySpan<byte> data)
    {
        return data is [0xB3, <= 200, <= 200]
            ? new ChannelPair<Intensity>(new Intensity(data[1]), new Intensity(data[2]))
            : throw new ProtocolException("Invalid B3 notification.");
    }

    public static ButtonReport DecodeButtons(ReadOnlySpan<byte> data)
    {
        return data.Length == 16 && data[0] == 0xD0
            ? new ButtonReport(data[1], BinaryPrimitives.ReadUInt16LittleEndian(data[2..]))
            : throw new ProtocolException("Invalid button notification.");
    }
}