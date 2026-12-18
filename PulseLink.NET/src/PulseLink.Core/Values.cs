namespace PulseLink;

public enum Channel
{
    A,
    B
}

public enum DeviceKind
{
    Unknown,
    CoyoteV2,
    CoyoteV3,
    PawPrints10,
    PawPrints11,
    Civet,
    Opossum
}

public enum ConnectionState
{
    Disconnected,
    Connecting,
    Initializing,
    Ready,
    Degraded,
    Reconnecting,
    Closing
}

public readonly record struct ChannelPair<T>(T A, T B)
{
    public T this[Channel channel] =>
        channel switch
        {
            Channel.A => A,
            Channel.B => B,
            _ => throw new ArgumentOutOfRangeException(nameof(channel))
        };
}

public readonly record struct Intensity
{
    public Intensity(int value)
    {
        if (value is < 0 or > 200) throw new ArgumentOutOfRangeException(nameof(value));
        Value = (byte)value;
    }

    public byte Value { get; }

    public static Intensity Zero => default;
}

public readonly record struct CoyoteV2Intensity
{
    public CoyoteV2Intensity(int value)
    {
        if (value is < 0 or > 2047) throw new ArgumentOutOfRangeException(nameof(value));
        Value = (ushort)value;
    }

    public ushort Value { get; }

    public Intensity Display => new(Math.Min(200, Value / 7));

    public static CoyoteV2Intensity FromDisplay(Intensity display)
    {
        return new CoyoteV2Intensity(display.Value * 7);
    }
}

public readonly record struct BatteryLevel
{
    public BatteryLevel(int value)
    {
        if (value is < 0 or > 100)
            throw new ArgumentOutOfRangeException(nameof(value));
        Value = (byte)value;
    }

    public byte Value { get; }
}

public readonly record struct PulseAmplitude
{
    public PulseAmplitude(int value)
    {
        if (value is < 0 or > 100)
            throw new ArgumentOutOfRangeException(nameof(value));
        Value = (byte)value;
    }

    public byte Value { get; }
}

public readonly record struct IntensityDelta
{
    public IntensityDelta(int value)
    {
        if (value is < -200 or > 200)
            throw new ArgumentOutOfRangeException(nameof(value));
        Value = (short)value;
    }

    public short Value { get; }
}

public readonly record struct PulseInterval
{
    private readonly ushort _offset;

    public PulseInterval(int milliseconds)
    {
        if (milliseconds is < 10 or > 1000)
            throw new ArgumentOutOfRangeException(nameof(milliseconds));
        _offset = (ushort)(milliseconds - 10);
    }

    public int Milliseconds => _offset + 10;
}

public readonly record struct Pressure(short CentiKpa)
{
    public decimal Kpa => CentiKpa / 100m;
}

public class PulseLinkException(
    string message,
    Exception? inner = null)
    : Exception(message, inner);

public sealed class ProtocolException(string message) : PulseLinkException(message);

public class TransportException(
    string message,
    Exception? inner = null)
    : PulseLinkException(message, inner);

public sealed class DeviceDisconnectedException()
    : TransportException("Device disconnected.");

public sealed class SafetyLimitException()
    : PulseLinkException("Operation exceeds the configured output policy.");

public sealed class IntensityAckTimeoutException()
    : PulseLinkException("Intensity acknowledgement timed out.");