using System.Globalization;
using Newtonsoft.Json.Linq;
using PulseLink.WebSockets.Protocol;

namespace PulseLink.WebSockets;

public sealed record OperationOptions(
    int Priority = 1,
    int DurationMs = 0,
    bool Immediate = false,
    TimeSpan? Timeout = null,
    uint? Sequence = null);

public sealed record RemoteOperation(
    string RequestId,
    Task<OperationResult> Completion);

public abstract class RemoteDeviceSnapshot
{
    private readonly JObject _raw;

    internal RemoteDeviceSnapshot(JObject data)
    {
        _raw = data;
    }

    public string SlotId => V4.Text(_raw, "slotId");
    public string Name => (string)_raw["name"]!;
    public string Type => V4.Text(_raw, "type");
    public JObject Raw => (JObject)_raw.DeepClone();

    public byte? Battery => Byte("power") ?? Byte("battery");

    public bool? HasDevice =>
        _raw["slotState"]?["hasDevice"] is JValue { Value: bool b } ? b : null;

    public string? MarkLight => _raw["slotState"]?["markLight"]?.ToString();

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
    internal CoyoteSnapshot(JObject raw) : base(raw)
    {
    }

    public ChannelPair<byte?> Intensity => new(Byte("intensityA"), Byte("intensityB"));
    public ChannelPair<byte?> ChannelStatus => new(Byte("channelAStatus"), Byte("channelBStatus"));
}

public sealed class OpossumSnapshot : RemoteDeviceSnapshot
{
    internal OpossumSnapshot(JObject raw) : base(raw)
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
    internal CivetSnapshot(JObject raw) : base(raw)
    {
    }

    public byte? EdgeState =>
        byte.TryParse(
            Raw["slotState"]?["edge"]?["edgeState"]?.ToString(),
            out var n)
            ? n
            : null;

    public double? Pressure =>
        double.TryParse(
            Property("pressure")?.ToString(),
            NumberStyles.Float,
            CultureInfo.InvariantCulture,
            out var value)
            ? value
            : null;
}

public sealed class UnknownDeviceSnapshot : RemoteDeviceSnapshot
{
    internal UnknownDeviceSnapshot(JObject raw) : base(raw)
    {
    }
}

public sealed class RemoteDevice
{
    private readonly AppClient _app;
    private volatile JObject _data;

    internal RemoteDevice(AppClient app, JObject item)
    {
        _app = app;
        SlotId = V4.Text(item, "slotId");
        Type = V4.Text(item, "type");
        _data = (JObject)item.DeepClone();
    }

    public string SlotId { get; }
    public string Type { get; }
    public string Name => (string)_data["name"]!;

    public RemoteDeviceSnapshot Snapshot =>
        Type switch
        {
            "COYOTE_020" or "COYOTE_030" => new CoyoteSnapshot(_data),
            "BMTR_1" => new OpossumSnapshot(_data),
            "OVC_1" => new CivetSnapshot(_data),
            _ => new UnknownDeviceSnapshot(_data)
        };

    internal void Replace(JObject item)
    {
        _data = (JObject)item.DeepClone();
    }

    internal void Merge(JObject patch)
    {
        var merged = (JObject)_data.DeepClone();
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

        _data = merged;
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

    public Task<RemoteOperation> AppendPulseAsync(
        Channel channel,
        IEnumerable<byte[]> frames,
        OperationOptions? options = null,
        CancellationToken token = default)
    {
        var values = new JArray();
        foreach (var frame in frames)
            values.Add(BitConverter.ToString(frame).Replace("-", ""));
        return OperateAsync(
            ActionType.AppendPulseData,
            channel,
            values,
            options ?? new OperationOptions(),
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