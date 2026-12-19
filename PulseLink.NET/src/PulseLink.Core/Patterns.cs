namespace PulseLink.Patterns;

public readonly record struct PulseSample(
    PulseInterval Interval,
    PulseAmplitude Amplitude);

public readonly record struct WaveformFrame
{
    private readonly PulseSample _first, _second, _third, _fourth;

    public WaveformFrame(
        PulseSample first,
        PulseSample second,
        PulseSample third,
        PulseSample fourth)
    {
        (_first, _second, _third, _fourth) = (first, second, third, fourth);
        IsActive = true;
    }

    public bool IsActive { get; }
    public static WaveformFrame Silent => default;

    public PulseSample this[int index] =>
        index switch
        {
            0 => _first,
            1 => _second,
            2 => _third,
            3 => _fourth,
            _ => throw new ArgumentOutOfRangeException(nameof(index))
        };

    public static WaveformFrame Repeat(PulseSample sample)
    {
        return new WaveformFrame(sample, sample, sample, sample);
    }
}

public readonly record struct PatternFrame(
    WaveformFrame A,
    WaveformFrame B);

public sealed class Pattern
{
    public const int FrameMilliseconds = 100;
    private readonly PatternFrame[] _frames;

    public Pattern(IEnumerable<PatternFrame> frames)
    {
        _frames = [.. frames];
        if (Count == 0)
            throw new ArgumentException("A pattern needs at least one frame.", nameof(frames));
    }

    public int Count => _frames.Length;
    public TimeSpan Duration => TimeSpan.FromMilliseconds((long)Count * FrameMilliseconds);

    public PatternFrame this[int index] => _frames[index];

    /// <summary>Creates an independent cursor. Pass null for continuous looping.</summary>
    public PatternCursor CreateCursor(int? loops = 1)
    {
        return new PatternCursor(this, loops);
    }

    public PatternFrame? At(TimeSpan elapsed, int loops = 1)
    {
#if NET8_0_OR_GREATER
        ArgumentOutOfRangeException.ThrowIfLessThan(loops, 1);
        ArgumentOutOfRangeException.ThrowIfLessThan(elapsed, TimeSpan.Zero);
#else
        if (loops < 1)
            throw new ArgumentOutOfRangeException(nameof(loops));
        if (elapsed < TimeSpan.Zero)
            throw new ArgumentOutOfRangeException(nameof(elapsed));
#endif
        return IndexAt(elapsed, loops) is { } index ? _frames[index] : null;
    }

    internal int? IndexAt(TimeSpan elapsed, int? loops)
    {
        var index = elapsed.Ticks / (FrameMilliseconds * TimeSpan.TicksPerMillisecond);
        return index / Count >= loops ? null : (int)(index % Count);
    }
}

public sealed class PatternCursor
{
    private readonly int? _loops;
    private readonly Pattern _pattern;

    internal PatternCursor(Pattern pattern, int? loops)
    {
        if (loops is <= 0) throw new ArgumentOutOfRangeException(nameof(loops));
        _pattern = pattern;
        _loops = loops;
    }

    public TimeSpan Elapsed { get; private set; }
    public int? FrameIndex => _pattern.IndexAt(Elapsed, _loops);
    public PatternFrame? Current => FrameIndex is { } index ? _pattern[index] : null;

    public void Reset()
    {
        Elapsed = TimeSpan.Zero;
    }

    public PatternFrame? Advance(TimeSpan delta)
    {
#if NET8_0_OR_GREATER
        ArgumentOutOfRangeException.ThrowIfLessThan(delta, TimeSpan.Zero);
#else
        if (delta < TimeSpan.Zero) throw new ArgumentOutOfRangeException(nameof(delta));
#endif
        Elapsed = delta > TimeSpan.MaxValue - Elapsed ? TimeSpan.MaxValue : Elapsed + delta;
        return Current;
    }
}

public sealed class PatternBuilder
{
    private readonly List<PatternFrame> _frames = [];

    public PatternBuilder Append(WaveformFrame a, WaveformFrame b, int repeats = 1)
    {
#if NET8_0_OR_GREATER
        ArgumentOutOfRangeException.ThrowIfLessThan(repeats, 1);
#else
        if (repeats < 1)
            throw new ArgumentOutOfRangeException(nameof(repeats));
#endif
        for (var i = 0; i < repeats; i++)
            _frames.Add(new PatternFrame(a, b));
        return this;
    }

    public PatternBuilder Append(Pattern pattern)
    {
        for (var i = 0; i < pattern.Count; i++)
            _frames.Add(pattern[i]);
        return this;
    }

    public Pattern Build()
    {
        return new Pattern(_frames);
    }
}