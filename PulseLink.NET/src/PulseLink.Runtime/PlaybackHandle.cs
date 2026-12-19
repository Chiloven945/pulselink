using PulseLink.Patterns;

namespace PulseLink.Runtime;

/// <summary>Pass null for Loops to repeat until stopped. Replacement requires explicit opt-in.</summary>
public sealed record PlaybackOptions(int? Loops = 1, bool Replace = false);

public enum PlaybackEndReason
{
    Completed,
    Stopped,
    Cancelled,
    Replaced,
    SchedulerLag,
    LinkLost,
    Shutdown,
    Failed
}

/// <summary>Zero-based position of the next frame. At the end LoopIndex equals the loop count.</summary>
public readonly record struct PlaybackPosition(
    int LoopIndex,
    int NextFrame,
    bool IsPaused);

/// <summary>Delay from the scheduled tick and number of expired frames at that tick.</summary>
public readonly record struct PlaybackTiming(TimeSpan Delay, long SkippedFrames);

/// <summary>
/// Controls one playback on its original connection. Await Completion for its final
/// outcome.
/// </summary>
public sealed class PlaybackHandle
{
    private readonly CoyoteV3Session _owner;

    internal PlaybackHandle(
        CoyoteV3Session owner,
        long id,
        Pattern pattern,
        int? loops,
        CancellationTokenSource lifetime)
    {
        _owner = owner;
        Id = id;
        Pattern = pattern;
        Total = loops.HasValue ? (long)pattern.Count * loops.Value : long.MaxValue;
        Lifetime = lifetime;
        Segment = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
    }

    internal Pattern Pattern { get; }
    internal long Total { get; }
    internal long Next { get; set; }
    internal CancellationTokenSource Lifetime { get; }
    internal CancellationTokenSource Segment { get; set; }
    internal TaskCompletionSource<bool>? Paused { get; set; }
    internal TaskCompletionSource<bool>? ResumeSignal { get; set; }
    internal PlaybackEndReason? RequestedEnd { get; set; }

    public long Id { get; }
    public bool IsFinished => Completion.IsCompleted;
    public PlaybackEndReason? EndReason => IsFinished ? RequestedEnd : null;
    public Task Completion { get; internal set; } = Task.CompletedTask;
    public PlaybackPosition Position => _owner.PositionOf(this);

    /// <summary>Waits for the in-flight frame and a silent write. The next frame is retained.</summary>
    public Task PauseAsync()
    {
        return _owner.PauseAsync(this);
    }

    /// <summary>Schedules the next frame of a successfully paused playback.</summary>
    public void Resume()
    {
        _owner.ResumePlayback(this);
    }

    /// <summary>Ends only this timeline and silences its waveform while preserving intensity.</summary>
    public Task StopAsync()
    {
        return _owner.StopPlaybackAsync(this);
    }
}