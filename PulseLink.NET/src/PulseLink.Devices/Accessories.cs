using System.Diagnostics;
using PulseLink.Protocol;
using PulseLink.Protocol.Coyote.V2;
using PulseLink.Transport;

namespace PulseLink.Devices;

public sealed class CoyoteV2Session : DeviceSession
{
    private static readonly GattAddress IntensityAddress = new(0x180B, 0x1504);

    private static readonly ChannelPair<GattAddress> Pulses = new(
        new GattAddress(0x180B, 0x1505),
        new GattAddress(0x180B, 0x1506));

    private long _feedbackRevision;
    private ChannelPair<CoyoteV2Intensity>? _intensity;

    internal CoyoteV2Session(IGattConnection link) : base(link, DeviceKind.CoyoteV2)
    {
    }

    public EventStream<ChannelPair<CoyoteV2Intensity>> IntensityChanges { get; } = new();

    public ChannelPair<CoyoteV2Intensity>? Intensity
    {
        get
        {
            lock (StateLock)
            {
                return _intensity;
            }
        }
    }

    protected override Task InitializeAsync(CancellationToken token)
    {
        foreach (
            var address in new[]
            {
                IntensityAddress,
                Pulses.A,
                Pulses.B
            })
            Link.Require(address, GattProperties.Write | GattProperties.WriteWithoutResponse);
        return ListenAsync(
            IntensityAddress,
            data =>
            {
                var values = PwmCodec.Decode(data.Span);
                _feedbackRevision++;
                _intensity = values;
                IntensityChanges.Publish(values);
            },
            token);
    }

    public Task SetIntensityAsync(
        ChannelPair<CoyoteV2Intensity> values,
        CancellationToken token = default)
    {
        return RunAsync(t => ChangeIntensityAsync(_ => values, t), token);
    }

    /// <summary>Preserves the other channel's last known wire value, using zero if unknown.</summary>
    public Task SetChannelIntensityAsync(
        Channel channel,
        CoyoteV2Intensity value,
        CancellationToken token = default)
    {
        return RunAsync(t => ChangeIntensityAsync(pair => pair.With(channel, value), t), token);
    }

    private async Task ChangeIntensityAsync(
        Func<ChannelPair<CoyoteV2Intensity>, ChannelPair<CoyoteV2Intensity>> change,
        CancellationToken token)
    {
        long revision;
        ChannelPair<CoyoteV2Intensity> next;
        lock (StateLock)
        {
            revision = _feedbackRevision;
            next = change(_intensity ?? default);
        }

        await WriteAsync(IntensityAddress, PwmCodec.Encode(next), token).ConfigureAwait(false);
        lock (StateLock)
        {
            if (_feedbackRevision == revision) _intensity = next;
        }
    }

    public Task PulseAsync(Channel channel, PwmPulse pulse, CancellationToken token = default)
    {
        return RunAsync(t => WriteAsync(Pulses[channel], pulse.Encode(), t), token);
    }

    protected override async Task ZeroAsync(CancellationToken token)
    {
        lock (StateLock)
        {
            _intensity = null;
        }

        System.Runtime.ExceptionServices.ExceptionDispatchInfo? failure = null;
        var zero = new byte[3];
        foreach (var address in new[] { IntensityAddress, Pulses.A, Pulses.B })
        {
            try
            {
                await Link.SendAsync(address, zero, token).ConfigureAwait(false);
                if (address == IntensityAddress)
                    lock (StateLock)
                    {
                        _intensity = default(ChannelPair<CoyoteV2Intensity>);
                    }
            }
            catch (Exception error) when (!token.IsCancellationRequested)
            {
                failure ??= System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(error);
            }
        }

        failure?.Throw();
    }

    protected override void Complete()
    {
        IntensityChanges.Complete();
    }
}

public sealed class CivetSession : DeviceSession
{
    private PressureReport? _latestReport;

    internal CivetSession(IGattConnection link) : base(link, DeviceKind.Civet)
    {
    }

    public PressureReport? LatestReport
    {
        get
        {
            lock (StateLock)
            {
                return _latestReport;
            }
        }
    }

    public EventStream<PressureReport> Reports { get; } = new();

    protected override Task InitializeAsync(CancellationToken token)
    {
        return ListenAsync(
            Notify,
            data =>
            {
                var report = CivetCodec.Decode(data.Span);
                _latestReport = report;
                Reports.Publish(report);
            },
            token);
    }

    public Task ReportAsync(bool enabled, byte color = 0, CancellationToken token = default)
    {
        return SendAsync(CivetCodec.Report(enabled, color), token);
    }

    public Task ConfigureAsync(
        bool reset,
        byte? orientation = null,
        CancellationToken token = default)
    {
        return SendAsync(CivetCodec.Configure(reset, orientation), token);
    }

    protected override Task ZeroAsync(CancellationToken token)
    {
        return Link.SendAsync(Command, CivetCodec.Report(false), token);
    }

    protected override void Complete()
    {
        Reports.Complete();
    }
}

public sealed record PawPrintsSnapshot(
    PawPrintsMessage.Info? Info = null,
    PawPrintsMessage.Sensor? Sensor = null,
    PawPrintsMessage.Activated? LastActivation = null,
    PawPrintsMessage.Deactivated? LastDeactivation = null,
    PawPrintsMessage.ParameterChanged? LastParameter = null,
    PawPrintsMessage.Angles? Angles = null);

public sealed class PawPrintsSession : DeviceSession
{
    private volatile PawPrintsSnapshot _snapshot = new();

    internal PawPrintsSession(IGattConnection link, DeviceKind kind) : base(link, kind)
    {
    }

    public PawPrintsSnapshot Snapshot => _snapshot;

    public EventStream<PawPrintsMessage> Messages { get; } = new();

    protected override async Task InitializeAsync(CancellationToken token)
    {
        await ZeroAsync(token).ConfigureAwait(false);
        await ListenAsync(
                Notify,
                data =>
                {
                    var message = PawPrintsMessage.Decode(data.Span);
                    _snapshot = message switch
                    {
                        PawPrintsMessage.Info value => _snapshot with
                        {
                            Info = value
                        },
                        PawPrintsMessage.Sensor value => _snapshot with
                        {
                            Sensor = value
                        },
                        PawPrintsMessage.Activated value => _snapshot with
                        {
                            LastActivation = value
                        },
                        PawPrintsMessage.Deactivated value => _snapshot with
                        {
                            LastDeactivation = value
                        },
                        PawPrintsMessage.ParameterChanged value => _snapshot with
                        {
                            LastParameter = value
                        },
                        PawPrintsMessage.Angles value => _snapshot with
                        {
                            Angles = value
                        },
                        _ => _snapshot
                    };
                    if (message is PawPrintsMessage.Info info) Battery = info.Battery;
                    Messages.Publish(message);
                },
                token)
            .ConfigureAwait(false);
    }

    public Task ConfigureAsync(TriggerConfiguration config, CancellationToken token = default)
    {
        return SendAsync(config.Encode(), token);
    }

    public Task ResetParameterAsync(CancellationToken token = default)
    {
        return SendAsync([0x5F], token);
    }

    public Task DetectAnglesAsync(CancellationToken token = default)
    {
        return SendAsync([0x60], token);
    }

    public Task SetLightAsync(byte color, CancellationToken token = default)
    {
        return SendAsync([0x70, color], token);
    }

    public Task FlashAsync(
        byte a,
        byte b,
        byte speed,
        CancellationToken token = default)
    {
        return SendAsync([0x70, a, b, speed], token);
    }

    protected override Task ZeroAsync(CancellationToken token)
    {
        return Link.SendAsync(Command, TriggerConfiguration.None().Encode(), token);
    }

    protected override void Complete()
    {
        Messages.Complete();
    }
}

public sealed class OpossumSession : DeviceSession
{
    private ButtonReport? _latestButtons;
    private ChannelPair<Intensity>? _reportedIntensity;
    private ChannelPair<Vibration> _vibration;

    internal OpossumSession(IGattConnection link) : base(link, DeviceKind.Opossum)
    {
    }

    public ButtonReport? LatestButtons
    {
        get
        {
            lock (StateLock)
            {
                return _latestButtons;
            }
        }
    }

    public ChannelPair<Intensity>? ReportedIntensity
    {
        get
        {
            lock (StateLock)
            {
                return _reportedIntensity;
            }
        }
    }

    public EventStream<ButtonReport> Buttons { get; } = new();
    public EventStream<ChannelPair<Intensity>> IntensityChanges { get; } = new();

    protected override Task InitializeAsync(CancellationToken token)
    {
        return ListenAsync(
            Notify,
            data =>
            {
                if (data.Span is [0xB3, ..])
                {
                    var values = OpossumCodec.DecodeIntensity(data.Span);
                    _reportedIntensity = values;
                    IntensityChanges.Publish(values);
                }
                else
                {
                    var report = OpossumCodec.DecodeButtons(data.Span);
                    _latestButtons = report;
                    Buttons.Publish(report);
                }
            },
            token);
    }

    public Task SetIndicatorAsync(byte color, bool buttons, CancellationToken token = default)
    {
        return SendAsync(OpossumCodec.Indicator(color, buttons), token);
    }

    public Task SetIntensityAsync(Intensity? a, Intensity? b, CancellationToken token = default)
    {
        return SendAsync(OpossumCodec.SetIntensity(a, b), token);
    }

    public Task SetChannelIntensityAsync(
        Channel channel,
        Intensity value,
        CancellationToken token = default)
    {
        var pair = default(ChannelPair<Intensity?>).With(channel, value);
        return SetIntensityAsync(pair.A, pair.B, token);
    }

    public Task VibrateAsync(Vibration a, Vibration b, CancellationToken token = default)
    {
        return RunAsync(t => WriteVibrationAsync(new ChannelPair<Vibration>(a, b), t), token);
    }

    public Task VibrateChannelAsync(
        Channel channel,
        Vibration vibration,
        CancellationToken token = default)
    {
        return RunAsync(t => WriteVibrationAsync(_vibration.With(channel, vibration), t), token);
    }

    private async Task WriteVibrationAsync(ChannelPair<Vibration> values, CancellationToken token)
    {
        await WriteAsync(Command, OpossumCodec.Vibrate(values.A, values.B), token)
            .ConfigureAwait(false);
        _vibration = values;
    }

    public Task PlayAsync(
        IReadOnlyList<ChannelPair<Vibration>> frames,
        CancellationToken token = default)
    {
        return RunAsync(
            async t =>
            {
                var watch = Stopwatch.StartNew();
                try
                {
                    while (true)
                    {
                        var index = watch.ElapsedMilliseconds / 25;
                        if (index >= frames.Count) break;
                        var frame = frames[(int)index];
                        await WriteAsync(Command, OpossumCodec.Vibrate(frame.A, frame.B), t)
                            .ConfigureAwait(false);
                        var delay = (index + 1) * 25 - watch.ElapsedMilliseconds;
                        if (delay > 0) await Task.Delay((int)delay, t).ConfigureAwait(false);
                    }
                }
                finally
                {
                    _vibration = default;
                    using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(1));
                    await Link
                        .SendAsync(Command, OpossumCodec.Vibrate(default, default), timeout.Token)
                        .ConfigureAwait(false);
                }
            },
            token);
    }

    public Task SyncDisplayAsync(Intensity a, Intensity b, CancellationToken token = default)
    {
        return Link.NegotiatedMtu is >= 24
            ? SendAsync(OpossumCodec.Display(a, b), token)
            : throw new TransportException(
                "Display sync requires a negotiated MTU of at least 24.");
    }

    protected override async Task ZeroAsync(CancellationToken token)
    {
        _vibration = default;
        try
        {
            await Link
                .SendAsync(Command, OpossumCodec.Vibrate(default, default), token)
                .ConfigureAwait(false);
        }
        finally
        {
            await Link
                .SendAsync(
                    Command,
                    OpossumCodec.SetIntensity(new Intensity(0), new Intensity(0)),
                    token)
                .ConfigureAwait(false);
        }
    }

    protected override void Complete()
    {
        Buttons.Complete();
        IntensityChanges.Complete();
    }
}
