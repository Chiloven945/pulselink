using System.Globalization;
using Newtonsoft.Json.Linq;
using PulseLink.Patterns;
using PulseLink.Protocol.Coyote.V2;
using PulseLink.Protocol.Coyote.V3;
using PulseLink.WebSockets.Protocol;

namespace PulseLink.WebSockets;

public sealed record OperationOptions(
    int Priority = 1,
    int DurationMs = 0,
    bool Immediate = false,
    TimeSpan? Timeout = null,
    uint? Sequence = null)
{
    public PulseFrameEncoding FrameEncoding { get; init; }
}

public enum PulseFrameEncoding
{
    Hexadecimal,
    NumericArray
}

public sealed record RemoteOperation(
    string RequestId,
    Task<OperationResult> Completion);

public abstract class RemoteDeviceSnapshot
{
    private readonly JObject _raw;

    internal RemoteDeviceSnapshot(JObject data, long revision)
    {
        _raw = data;
        Revision = revision;
    }

    public long Revision { get; }
    public uint? Id => uint.TryParse(_raw["id"]?.ToString(), out var id) ? id : null;
    public string SlotId => V4.Text(_raw, "slotId");
    public string Name => (string)_raw["name"]!;
    public string Type => V4.Text(_raw, "type");
    public JObject Raw => (JObject)_raw.DeepClone();
    public JObject Props => (JObject?)_raw["props"]?.DeepClone() ?? new JObject();
    public JObject SlotState => (JObject?)_raw["slotState"]?.DeepClone() ?? new JObject();

    public DeviceKind Kind =>
        Type switch
        {
            "COYOTE_020" => DeviceKind.CoyoteV2,
            "COYOTE_030" => DeviceKind.CoyoteV3,
            "BMTR_1" => DeviceKind.Opossum,
            "OVC_1" => DeviceKind.Civet,
            _ => DeviceKind.Unknown
        };

    public byte? Battery => Byte("power") ?? Byte("battery");

    public bool? HasDevice =>
        _raw["slotState"]?["hasDevice"] is JValue { Value: bool b } ? b : null;

    public string? MarkLight => _raw["slotState"]?["markLight"]?.ToString();

    protected JToken? SlotProperty(string key)
    {
        return _raw["slotState"]?[key];
    }

    protected JToken? Property(string key)
    {
        return _raw["props"]?[key];
    }

    protected byte? Byte(string key)
    {
        return byte.TryParse(
            Property(key)?.ToString(),
            out var value)
            ? value
            : null;
    }
}

public sealed class CoyoteSnapshot : RemoteDeviceSnapshot
{
    internal CoyoteSnapshot(JObject raw, long revision) : base(raw, revision)
    {
    }

    public ChannelPair<byte?> Intensity => new(Byte("intensityA"), Byte("intensityB"));
    public ChannelPair<byte?> ChannelStatus => new(Byte("channelAStatus"), Byte("channelBStatus"));
    public ChannelPair<JToken?> ComfortLimits => new(Limit("channelA"), Limit("channelB"));

    private JToken? Limit(string channel)
    {
        return (SlotProperty(channel) as JObject)?["comfortLimit"]?.DeepClone();
    }
}

public sealed class OpossumSnapshot : RemoteDeviceSnapshot
{
    internal OpossumSnapshot(JObject raw, long revision) : base(raw, revision)
    {
    }

    public byte? Mode => Byte("mode");
    public ChannelPair<byte?> Intensity => new(Byte("intensityA"), Byte("intensityB"));
    public ChannelPair<bool?> Connected => new(Status("channelAStatus"), Status("channelBStatus"));

    private bool? Status(string key)
    {
        return Property(key) is JValue { Value: bool status } ? status : null;
    }
}

public sealed class CivetSnapshot : RemoteDeviceSnapshot
{
    internal CivetSnapshot(JObject raw, long revision) : base(raw, revision)
    {
    }

    public byte? EdgeState =>
        byte.TryParse(
            (SlotProperty("edge") as JObject)?["edgeState"]?.ToString(),
            out var n)
            ? n
            : null;

    public double? Pressure =>
        double.TryParse(
            (Property("pressure") as JValue)?.ToString(CultureInfo.InvariantCulture),
            NumberStyles.Float,
            CultureInfo.InvariantCulture,
            out var value)
        && double.IsFinite(value)
            ? value
            : null;
}

public sealed class UnknownDeviceSnapshot : RemoteDeviceSnapshot
{
    internal UnknownDeviceSnapshot(JObject raw, long revision) : base(raw, revision)
    {
    }
}

public sealed class RemoteDevice
{
    private readonly AppClient _app;
    private readonly EventStream<RemoteDeviceSnapshot> _updates = new();
    private volatile RemoteDeviceSnapshot _snapshot;

    internal RemoteDevice(AppClient app, JObject item, long revision)
    {
        _app = app;
        SlotId = V4.Text(item, "slotId");
        Type = V4.Text(item, "type");
        _snapshot = CreateSnapshot((JObject)item.DeepClone(), revision);
    }

    public string SlotId { get; }
    public string Type { get; }
    public string Name => _snapshot.Name;
    public DeviceKind Kind => _snapshot.Kind;
    public RemoteDeviceSnapshot Snapshot => _snapshot;

    /// <summary>Yields future revisions until the slot is removed, replaced or disconnected.</summary>
    public IAsyncEnumerable<RemoteDeviceSnapshot> UpdatesAsync(CancellationToken token = default)
    {
        return _updates.ReadAsync(token);
    }

    internal void Detach()
    {
        _updates.Complete();
    }

    private RemoteDeviceSnapshot CreateSnapshot(JObject data, long revision)
    {
        return Type switch
        {
            "COYOTE_020" or "COYOTE_030" => new CoyoteSnapshot(data, revision),
            "BMTR_1" => new OpossumSnapshot(data, revision),
            "OVC_1" => new CivetSnapshot(data, revision),
            _ => new UnknownDeviceSnapshot(data, revision)
        };
    }

    internal void Replace(JObject item, long revision)
    {
        _snapshot = CreateSnapshot((JObject)item.DeepClone(), revision);
        _updates.Publish(_snapshot);
    }

    internal void Merge(JObject patch, long revision)
    {
        var merged = _snapshot.Raw;
        foreach (
            var field in new[]
            {
                "props",
                "slotState"
            })
        {
            if (patch[field] is not JObject update)
                continue;

            if (merged[field] is not JObject existing)
                merged[field] = update.DeepClone();
            else
                existing.Merge(
                    update,
                    new JsonMergeSettings
                    {
                        MergeArrayHandling = MergeArrayHandling.Replace,
                        MergeNullValueHandling = MergeNullValueHandling.Merge
                    });
        }

        _snapshot = CreateSnapshot(merged, revision);
        _updates.Publish(_snapshot);
    }

    public async Task ClearAsync(Channel? channel = null, CancellationToken token = default)
    {
        var obj = new JObject
        {
            ["s"] = SlotId
        };
        if (channel.HasValue)
            obj["c"] = (int)channel.Value;
        V4.Clear(obj);
        var call = await _app
            .StartAsync(
                "device.op.clear",
                obj,
                null,
                token,
                this)
            .ConfigureAwait(false);
        await call.Reply.ConfigureAwait(false);
    }

    public Task<RemoteOperation> ResetIntensityAsync(
        Channel channel,
        CancellationToken token = default)
    {
        return OperateAsync(
            ActionType.SetIntensity,
            channel,
            0,
            new OperationOptions(),
            token);
    }

    public Task<RemoteOperation> AddIntensityAsync(
        Channel channel,
        IntensityDelta delta,
        OperationOptions? options = null,
        CancellationToken token = default)
    {
        return OperateAsync(
            ActionType.AddIntensity,
            channel,
            delta.Value,
            options ?? new OperationOptions(),
            token);
    }

    public Task<RemoteOperation> SetTemporaryIntensityAsync(
        Channel channel,
        Intensity value,
        OperationOptions options,
        CancellationToken token = default)
    {
        return OperateAsync(
            ActionType.SetTempIntensity,
            channel,
            value.Value,
            options,
            token);
    }

    public Task<RemoteOperation> AppendPwmAsync(
        Channel channel,
        IEnumerable<PwmPulse> pulses,
        OperationOptions? options = null,
        CancellationToken token = default)
    {
        return Kind != DeviceKind.CoyoteV2
            ? throw new NotSupportedException("PWM pulses require Coyote V2.")
            : AppendPulseAsync(channel, pulses.Select(pulse => pulse.Encode()), options, token);
    }

    public Task<RemoteOperation> AppendWaveformsAsync(
        Channel channel,
        IEnumerable<WaveformFrame> frames,
        OperationOptions? options = null,
        CancellationToken token = default)
    {
        return Kind is not (DeviceKind.CoyoteV3 or DeviceKind.Opossum)
            ? throw new NotSupportedException("Version 3 frames require Coyote V3 or Opossum.")
            : AppendPulseAsync(
                channel,
                frames.Select(frame =>
                {
                    var bytes = new byte[8];
                    WaveformCodec.Write(frame, bytes);
                    return bytes;
                }),
                options,
                token);
    }

    public Task<RemoteOperation> AppendPulseAsync(
        Channel channel,
        IEnumerable<byte[]> frames,
        OperationOptions? options = null,
        CancellationToken token = default)
    {
        options ??= new OperationOptions();
        var values = new JArray();
        foreach (var frame in frames)
        {
            token.ThrowIfCancellationRequested();
            if (frame == null || frame.Length != (Type == "COYOTE_020" ? 3 : 8))
                throw new ProtocolException("Invalid pulse frame width.");
            values.Add(
                options.FrameEncoding switch
                {
                    PulseFrameEncoding.Hexadecimal => new JValue(
                        BitConverter.ToString(frame).Replace("-", "")),
                    PulseFrameEncoding.NumericArray => new JArray(frame.Select(b => (int)b)),
                    _ => throw new ArgumentOutOfRangeException(nameof(options))
                });
        }

        return OperateAsync(
            ActionType.AppendPulseData,
            channel,
            values,
            options,
            token);
    }

    private async Task<RemoteOperation> OperateAsync(
        ActionType action,
        Channel channel,
        JToken value,
        OperationOptions options,
        CancellationToken token)
    {
        if (Type is not ("COYOTE_020" or "COYOTE_030" or "BMTR_1"))
            throw new NotSupportedException(
                "This device does not accept pulse or intensity commands.");

        var obj = new JObject
        {
            ["s"] = SlotId,
            ["t"] = (int)action,
            ["c"] = (int)channel,
            ["v"] = value,
            ["p"] = options.Priority,
            ["d"] = options.DurationMs,
            ["im"] = options.Immediate
        };
        if (action == ActionType.AppendPulseData)
            obj["ver"] = Type == "COYOTE_020" ? 2 : 3;
        if (options.Sequence is { } sequence)
            obj["seq"] = sequence;
        V4.Operation(obj);
        var call = await _app
            .StartAsync("device.op", obj, options.Timeout, token, this)
            .ConfigureAwait(false);
        return new RemoteOperation(call.Id, FinishAsync(call.Reply, action, channel));
    }

    private async Task<OperationResult> FinishAsync(
        Task<JObject> reply,
        ActionType action,
        Channel channel)
    {
        var result = V4.Result(await reply.ConfigureAwait(false));
        return result.Action != action
            || (result.SlotId != null && result.SlotId != SlotId)
            || (result.Channel != null && result.Channel != channel)
                ? throw new ProtocolException("Mismatched device operation result.")
                : result;
    }
}