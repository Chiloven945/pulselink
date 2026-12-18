using Newtonsoft.Json;
using Newtonsoft.Json.Linq;

namespace PulseLink.WebSockets.Protocol;

public enum RelayType
{
    Unknown,
    Hello,
    ClientAttached,
    ClientDisconnected,
    ControllerAttached,
    ControllerDisconnected,
    Message,
    Heartbeat,
    Ping,
    Pong,
    IdleTimeout,
    Error
}

public enum RpcType
{
    Req,
    Resp,
    Ev
}

public enum AppEventType
{
    Unknown,
    DevicesSnapshot,
    DevicesPatch,
    SlotsPatch,
    CustomAction
}

public enum ActionType
{
    AppendPulseData = 0,
    AddIntensity = 3,
    SetTempIntensity = 4,
    SetIntensity = 7
}

public enum OperationEndReason
{
    Completed,
    Cleared,
    Replaced,
    Cancelled
}

public sealed record OperationResult(
    ActionType Action,
    OperationEndReason Reason,
    string? SlotId,
    Channel? Channel);

public static class V4
{
    private static ProtocolException Invalid(string name)
    {
        return new ProtocolException($"Invalid V4 field '{name}'.");
    }

    public static JObject Parse(string json)
    {
        try
        {
            using var input = new StringReader(json);
            using var reader = new JsonTextReader(input)
            {
                DateParseHandling = DateParseHandling.None,
                MaxDepth = 48
            };
            var obj = JObject.Load(
                reader,
                new JsonLoadSettings
                {
                    DuplicatePropertyNameHandling = DuplicatePropertyNameHandling.Error
                });
            if (reader.Read()) throw Invalid("json");
            return obj;
        }
        catch (JsonException)
        {
            throw Invalid("json");
        }
    }

    internal static string Text(JObject obj, string key)
    {
        return obj[key] is JValue { Value: string s } && s.Length > 0 ? s : throw Invalid(key);
    }

    private static long Number(
        JToken? value,
        string key,
        long min,
        long max)
    {
        if (value?.Type != JTokenType.Integer
            || !long.TryParse(value.ToString(), out var n)
            || n < min
            || n > max)
            throw Invalid(key);
        return n;
    }

    private static void Optional(JObject obj, string key, JTokenType type)
    {
        if (obj[key] is { } value && value.Type != type) throw Invalid(key);
    }

    public static RelayType Relay(JObject obj)
    {
        var type = Text(obj, "type") switch
        {
            "hello" => RelayType.Hello,
            "client_attached" => RelayType.ClientAttached,
            "client_disconnected" => RelayType.ClientDisconnected,
            "controller_attached" => RelayType.ControllerAttached,
            "controller_disconnected" => RelayType.ControllerDisconnected,
            "message" => RelayType.Message,
            "heartbeat" => RelayType.Heartbeat,
            "ping" => RelayType.Ping,
            "pong" => RelayType.Pong,
            "idle_timeout" => RelayType.IdleTimeout,
            "error" => RelayType.Error,
            _ => RelayType.Unknown
        };
        if (type is >= RelayType.Hello and <= RelayType.ControllerDisconnected
            || obj["clientId"] != null)
            Text(obj, "clientId");
        if (type == RelayType.Message && obj["data"] is not JObject) throw Invalid("data");
        if (type == RelayType.Pong && obj["ts"] != null)
            Number(obj["ts"], "ts", long.MinValue, long.MaxValue);
        if (type == RelayType.Error)
        {
            Optional(obj, "code", JTokenType.String);
            Optional(obj, "message", JTokenType.String);
        }

        return type;
    }

    public static RpcType Rpc(JObject obj)
    {
        switch (Text(obj, "t"))
        {
            case "req":
                Text(obj, "reqId");
                Text(obj, "m");
                return RpcType.Req;
            case "resp":
                Text(obj, "reqId");
                if (obj["result"] == null == (obj["error"] == null)) throw Invalid("result/error");
                if (obj["error"] != null) Text(obj, "error");
                return RpcType.Resp;
            case "ev":
                Event(obj);
                return RpcType.Ev;
            default: throw Invalid("t");
        }
    }

    internal static IEnumerable<JObject> Objects(JObject obj, string key, bool optional = false)
    {
        if (optional && obj[key] == null) yield break;
        if (obj[key] is not JArray items) throw Invalid(key);
        foreach (var item in items) yield return item as JObject ?? throw Invalid(key);
    }

    public static AppEventType Event(JObject obj)
    {
        var kind = Text(obj, "ev");
        switch (kind)
        {
            case "devices.snapshot":
            case "devices.patch":
            case "slots.patch":
                var patch = kind == "devices.patch";
                var slots = kind == "slots.patch";
                foreach (var device in Objects(
                             obj,
                             slots ? "slots" : patch ? "added" : "devices",
                             patch))
                {
                    Text(device, "slotId");
                    if (!slots)
                    {
                        Text(device, "type");
                        if (device["name"]?.Type != JTokenType.String) throw Invalid("name");
                    }

                    Optional(device, "props", JTokenType.Object);
                    Optional(device, "slotState", JTokenType.Object);
                }

                if (patch
                    && obj["removed"] is { } removed
                    && (removed is not JArray || removed.Any(i => i.Type != JTokenType.String)))
                    throw Invalid("removed");
                return slots ? AppEventType.SlotsPatch :
                    patch ? AppEventType.DevicesPatch : AppEventType.DevicesSnapshot;
            case "custom.action":
                Number(obj["action"], "action", 0, 9);
                return AppEventType.CustomAction;
            default: return AppEventType.Unknown;
        }
    }

    private static ActionType Action(JObject obj, string name)
    {
        var action = (int)Number(obj[name], name, 0, 7);
        return action is 0 or 3 or 4 or 7 ? (ActionType)action : throw Invalid(name);
    }

    public static ActionType Operation(JObject obj)
    {
        var action = Action(obj, "t");
        Text(obj, "s");
        Number(obj["c"], "c", 0, 1);
        if (obj["p"] != null) Number(obj["p"], "p", 0, 2);
        if (obj["d"] != null) Number(obj["d"], "d", 0, long.MaxValue);
        if (obj["seq"] != null) Number(obj["seq"], "seq", 0, uint.MaxValue);
        Optional(obj, "im", JTokenType.Boolean);
        var version = obj["ver"] == null ? 3 : (int)Number(obj["ver"], "ver", 2, 3);
        if (action == ActionType.AppendPulseData)
        {
            var length = version == 2 ? 3 : 8;
            if (obj["v"] is not JArray { Count: > 0 } frames) throw Invalid("v");
            foreach (var frame in frames)
                if (frame is JArray bytes && bytes.Count == length)
                    foreach (var b in bytes)
                        Number(b, "v", 0, 255);
                else if (frame is not JValue { Value: string hex }
                         || hex.Length != length * 2
                         || !hex.All(Uri.IsHexDigit))
                    throw Invalid("v");
        }
        else
        {
            Number(
                obj["v"],
                "v",
                action == ActionType.AddIntensity ? -200 : 0,
                action == ActionType.SetIntensity ? 0 : 200);
        }

        return action;
    }

    public static void Clear(JObject obj)
    {
        if (obj["s"] != null || obj["c"] != null) Text(obj, "s");
        if (obj["c"] != null) Number(obj["c"], "c", 0, 1);
    }

    public static OperationResult Result(JObject obj)
    {
        var reason = Text(obj, "reason") switch
        {
            "completed" => OperationEndReason.Completed,
            "cleared" => OperationEndReason.Cleared,
            "replaced" => OperationEndReason.Replaced,
            "cancelled" => OperationEndReason.Cancelled,
            _ => throw Invalid("reason")
        };
        var slot = obj["slotId"] == null ? null : Text(obj, "slotId");
        Channel? channel = obj["channel"] == null
            ? null
            : (Channel)Number(obj["channel"], "channel", 0, 1);
        return new OperationResult(Action(obj, "type"), reason, slot, channel);
    }
}