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

    internal CoyoteV2Session(IGattConnection link) : base(link, DeviceKind.CoyoteV2)
    {
    }

    public EventStream<ChannelPair<CoyoteV2Intensity>> IntensityChanges { get; } = new();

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
            data => IntensityChanges.Publish(PwmCodec.Decode(data.Span)),
            token);
    }

    public Task SetIntensityAsync(
        ChannelPair<CoyoteV2Intensity> values,
        CancellationToken token = default)
    {
        return RunAsync(t => WriteAsync(IntensityAddress, PwmCodec.Encode(values), t), token);
    }

    public Task PulseAsync(Channel channel, PwmPulse pulse, CancellationToken token = default)
    {
        return RunAsync(t => WriteAsync(Pulses[channel], pulse.Encode(), t), token);
    }

    protected override async Task ZeroAsync(CancellationToken token)
    {
        await Link
            .SendAsync(IntensityAddress, PwmCodec.Encode(default), token)
            .ConfigureAwait(false);
        await Link.SendAsync(Pulses.A, new byte[3], token).ConfigureAwait(false);
        await Link.SendAsync(Pulses.B, new byte[3], token).ConfigureAwait(false);
    }

    protected override void Complete()
    {
        IntensityChanges.Complete();
    }
}

public sealed class CivetSession : DeviceSession
{
    internal CivetSession(IGattConnection link) : base(link, DeviceKind.Civet)
    {
    }

    public EventStream<PressureReport> Reports { get; } = new();

    protected override Task InitializeAsync(CancellationToken token)
    {
        return ListenAsync(Notify, data => Reports.Publish(CivetCodec.Decode(data.Span)), token);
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

public sealed class PawPrintsSession : DeviceSession
{
    internal PawPrintsSession(IGattConnection link, DeviceKind kind) : base(link, kind)
    {
    }

    public EventStream<PawPrintsMessage> Messages { get; } = new();

    protected override async Task InitializeAsync(CancellationToken token)
    {
        await ZeroAsync(token).ConfigureAwait(false);
        await ListenAsync(
                Notify,
                data =>
                {
                    var message = PawPrintsMessage.Decode(data.Span);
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
    internal OpossumSession(IGattConnection link) : base(link, DeviceKind.Opossum)
    {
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
                    IntensityChanges.Publish(OpossumCodec.DecodeIntensity(data.Span));
                else Buttons.Publish(OpossumCodec.DecodeButtons(data.Span));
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

    public Task VibrateAsync(Vibration a, Vibration b, CancellationToken token = default)
    {
        return SendAsync(OpossumCodec.Vibrate(a, b), token);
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