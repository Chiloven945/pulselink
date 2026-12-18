using static System.Buffers.Binary.BinaryPrimitives;

namespace PulseLink.Protocol;

public sealed class TriggerConfiguration
{
    private readonly byte[] _data = new byte[17];

    private TriggerConfiguration(byte color, byte mode, byte eventId = 0)
    {
        _data[0] = 0x50;
        _data[1] = color;
        _data[2] = mode;
        _data[3] = eventId;
    }

    public byte[] Encode()
    {
        return (byte[])_data.Clone();
    }

    public static TriggerConfiguration None(byte color = 0)
    {
        return new TriggerConfiguration(color, 0);
    }

    public static TriggerConfiguration Sensor(byte color = 0)
    {
        return new TriggerConfiguration(color, 0xD0, 1);
    }

    public static TriggerConfiguration RandomReaction(
        byte color,
        byte eventId,
        ushort minDelay,
        ushort maxDelay,
        ushort seconds,
        byte increaseRate,
        byte decreaseOnRelease,
        byte decreaseRate,
        byte increaseOnActivation)
    {
        if (minDelay > maxDelay)
            throw new ArgumentOutOfRangeException(nameof(minDelay));

        var command = new TriggerConfiguration(color, 3, eventId);
        var data = command._data.AsSpan();

        WriteUInt16LittleEndian(data[4..], minDelay);
        WriteUInt16LittleEndian(data[6..], maxDelay);
        WriteUInt16LittleEndian(data[8..], seconds);

        data[10] = increaseRate;
        data[11] = decreaseOnRelease;
        data[12] = decreaseRate;
        data[13] = increaseOnActivation;

        return command;
    }

    public static TriggerConfiguration Probability(
        byte color,
        ReadOnlySpan<(byte Event, byte Probability)> events,
        ushort cooldownSeconds)
    {
        if (events.Length != 6)
            throw new ArgumentException("Expected six events.", nameof(events));

        var command = new TriggerConfiguration(color, 4);
        for (var i = 0; i < events.Length; i++)
        {
            command._data[3 + 2 * i] = events[i].Event;
            command._data[4 + 2 * i] = events[i].Probability;
        }

        WriteUInt16LittleEndian(command._data.AsSpan(15), cooldownSeconds);
        return command;
    }

    public static TriggerConfiguration ExternalVoltage(
        byte color,
        byte eventId,
        bool highImpedance,
        byte lower,
        byte upper,
        byte range)
    {
        var command = new TriggerConfiguration(color, 15, eventId)
        {
            _data =
            {
                [4] = highImpedance ? (byte)1 : (byte)0,
                [5] = lower,
                [6] = upper,
                [7] = range
            }
        };
        return command;
    }
}

public abstract record PawPrintsMessage
{
    private static sbyte Angle(ReadOnlySpan<byte> bytes)
    {
        return (sbyte)Math.Max(-128, Math.Min(127, ReadInt16LittleEndian(bytes) / 2));
    }

    private static (sbyte, sbyte) Pair(ReadOnlySpan<byte> bytes)
    {
        return (Angle(bytes), Angle(bytes[2..]));
    }

    public static PawPrintsMessage Decode(ReadOnlySpan<byte> data)
    {
        return data switch
        {
            [0x51, var color, var type, <= 100]
                => new Info(color, type, new BatteryLevel(data[3])),

            [0x5A, var color, var id, var p]
                => new Activated(color, id, p),

            [0x5B, var color, var id]
                => new Deactivated(color, id),

            [0x5C, var color, var id, var p]
                => new ParameterChanged(color, id, p),

            [0xD0, var color, var seq, var button, var acc, var x, var y, var z, var voltage]
                => new Sensor(color, seq, button, acc, (sbyte)x, (sbyte)y, (sbyte)z, voltage),

            [0xF1, 0x61, ..]
                when data.Length == 14
                => new Angles(
                    Pair(data[2..]),
                    Pair(data[6..]),
                    Pair(data[10..])),

            _
                => throw new ProtocolException("Invalid PawPrints notification.")
        };
    }

    public sealed record Info(
        byte Color,
        byte DeviceType,
        BatteryLevel Battery)
        : PawPrintsMessage;

    public sealed record Activated(
        byte Color,
        byte EventId,
        byte Parameter)
        : PawPrintsMessage;

    public sealed record Deactivated(
        byte Color,
        byte EventId)
        : PawPrintsMessage;

    public sealed record ParameterChanged(
        byte Color,
        byte EventId,
        byte Parameter)
        : PawPrintsMessage;

    public sealed record Sensor(
        byte Color,
        byte Sequence,
        byte Button,
        byte Acceleration,
        sbyte X,
        sbyte Y,
        sbyte Z,
        byte Voltage)
        : PawPrintsMessage;

    public sealed record Angles(
        (sbyte, sbyte) X,
        (sbyte, sbyte) Y,
        (sbyte, sbyte) Z)
        : PawPrintsMessage;
}