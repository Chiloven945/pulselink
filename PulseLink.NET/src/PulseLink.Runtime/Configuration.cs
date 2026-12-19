using System.Diagnostics;
using PulseLink.Protocol.Coyote.V3;

namespace PulseLink.Runtime;

public sealed record SafetyPolicy(ChannelPair<Intensity> MaxIntensity, Intensity? MaxDelta = null)
{
    public static SafetyPolicy ZeroOutput { get; } = new(default(ChannelPair<Intensity>));

    internal void Validate(
        Channel channel,
        IntensityOperation op,
        ChannelPair<Intensity>? observed,
        BfCommand settings)
    {
        int limit = Math.Min(MaxIntensity[channel].Value, settings.SoftLimits[channel].Value);
        int value = op.Value.Value;

        var valid = op.Mode switch
        {
            IntensityMode.Keep
                => true,

            IntensityMode.Set
                when value == 0
                => true,

            IntensityMode.Set
                => value <= limit
                && (MaxDelta is not { } max
                    || (observed is not null
                        && Math.Abs(value - observed.Value[channel].Value) <= max.Value)),

            IntensityMode.Increase
                => (MaxDelta is not { } incDelta || value <= incDelta.Value)
                && observed is not null
                && observed.Value[channel].Value + value <= limit,

            _
                => MaxDelta is not { } delta || value <= delta.Value
        };

        if (!valid)
            throw new SafetyLimitException();
    }
}

public sealed record ReconnectOptions(
    int MaxAttempts = 0,
    int InitialDelayMs = 500,
    int MaxDelayMs = 30000);

/// <summary>
/// Settings are written on each connection. The device can persist these soft limits
/// and balances.
/// </summary>
public sealed record CoyoteV3Options
{
    public SafetyPolicy Safety { get; init; } = SafetyPolicy.ZeroOutput;
    public BfCommand Settings { get; init; } = new(default);
    public TimeSpan AckTimeout { get; init; } = TimeSpan.FromSeconds(1);
    public TimeSpan WriteTimeout { get; init; } = TimeSpan.FromSeconds(2);
    public TimeSpan LagThreshold { get; init; } = TimeSpan.FromMilliseconds(500);
    public ReconnectOptions Reconnect { get; init; } = new();

    internal void Validate()
    {
        if (Safety == null || Settings == null || Reconnect == null)
            throw new ArgumentNullException(nameof(CoyoteV3Options));
        if (AckTimeout.TotalMilliseconds is < 1 or > int.MaxValue)
            throw new ArgumentOutOfRangeException(nameof(AckTimeout));
        if (WriteTimeout.TotalMilliseconds is < 1 or > int.MaxValue)
            throw new ArgumentOutOfRangeException(nameof(WriteTimeout));
        if (LagThreshold <= TimeSpan.Zero)
            throw new ArgumentOutOfRangeException(nameof(LagThreshold));
        if (Reconnect.MaxAttempts < 0
            || Reconnect.InitialDelayMs <= 0
            || Reconnect.MaxDelayMs < Reconnect.InitialDelayMs)
            throw new ArgumentOutOfRangeException(nameof(Reconnect));
    }
}

public sealed record CoyoteV3State(
    ConnectionState Connection,
    BatteryLevel? Battery = null,
    ChannelPair<Intensity>? Actual = null,
    BfCommand? AppliedSettings = null,
    bool Playing = false,
    int? PendingSequence = null,
    Exception? LastError = null)
{
    public B1Response? LastResponse { get; init; }
}

public abstract record CoyoteV3Event
{
    public sealed record Reconnecting(int Attempt, TimeSpan Delay) : CoyoteV3Event;

    public sealed record Reconnected : CoyoteV3Event;

    public sealed record ReconnectFailed(int Attempts, Exception Error) : CoyoteV3Event;

    public sealed record PlaybackStarted(long Id) : CoyoteV3Event;

    public sealed record PlaybackFinished(long Id, PlaybackEndReason Reason) : CoyoteV3Event;

    public sealed record SchedulerLag(long Id, TimeSpan Delay) : CoyoteV3Event;

    public sealed record AckTimeout(int Sequence) : CoyoteV3Event;

    public sealed record SequenceMismatch(int Expected, int Received) : CoyoteV3Event;
}

public interface IPlaybackClock
{
    TimeSpan Elapsed { get; }
    Task DelayAsync(TimeSpan delay, CancellationToken token);
}

internal sealed class PlaybackClock : IPlaybackClock
{
    private readonly Stopwatch _watch = Stopwatch.StartNew();
    public TimeSpan Elapsed => _watch.Elapsed;

    public Task DelayAsync(TimeSpan delay, CancellationToken token)
    {
        return Task.Delay(delay, token);
    }
}