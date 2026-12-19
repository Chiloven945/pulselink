using System.Globalization;
using Newtonsoft.Json.Linq;
using PulseLink.WebSockets.Protocol;

namespace PulseLink.WebSockets;

public sealed class AppClient
{
    private readonly Dictionary<string, RemoteDevice> _devices = [];
    private readonly List<string> _order = [];
    private readonly Dictionary<string, Pending> _requests = [];
    private readonly PulseLinkSocket _socket;
    private readonly Lock _sync = new();
    private bool _detached;
    private long _revision;

    internal AppClient(PulseLinkSocket socket, string id)
    {
        (_socket, ClientId) = (socket, id);
    }

    public string ClientId { get; }

    public bool IsConnected
    {
        get
        {
            lock (_sync)
            {
                return !_detached;
            }
        }
    }

    public EventStream<JObject> Events { get; } = new();

    public IReadOnlyList<RemoteDevice> Devices
    {
        get
        {
            lock (_sync)
            {
                return [.. _order.Select(slot => _devices[slot])];
            }
        }
    }

    public IReadOnlyList<RemoteDeviceSnapshot> Snapshots
    {
        get
        {
            lock (_sync)
            {
                return [.. _order.Select(slot => _devices[slot].Snapshot)];
            }
        }
    }

    public RemoteDevice GetDevice(string slotId)
    {
        lock (_sync)
        {
            return _devices.TryGetValue(slotId, out var device)
                ? device
                : throw new RemoteDeviceUnavailableException();
        }
    }

    public RemoteDeviceSnapshot? GetSnapshot(string slotId)
    {
        lock (_sync)
        {
            return _devices.TryGetValue(slotId, out var device) ? device.Snapshot : null;
        }
    }

    public async Task<IReadOnlyList<RemoteDevice>> GetDevicesAsync(
        CancellationToken token = default)
    {
        await RequestAsync("devices.get", null, token).ConfigureAwait(false);
        return Devices;
    }

    public Task PingAsync(CancellationToken token = default)
    {
        return RequestAsync("ping", null, token);
    }

    public async Task<long> PingTimestampAsync(CancellationToken token = default)
    {
        var reply = await RequestAsync("ping", null, token).ConfigureAwait(false);
        return long.TryParse(
            reply["timestamp"]?.ToString(),
            NumberStyles.Integer,
            CultureInfo.InvariantCulture,
            out var timestamp)
            ? timestamp
            : throw new ProtocolException("Expected a numeric ping response.");
    }

    public Task ClearAsync(CancellationToken token = default)
    {
        return RequestAsync("device.op.clear", null, token);
    }

    internal async Task<JObject> RequestAsync(string method, JObject? data, CancellationToken token)
    {
        var call = await StartAsync(method, data, null, token).ConfigureAwait(false);
        return await call.Reply.ConfigureAwait(false);
    }

    internal async Task<(string Id, Task<JObject> Reply)> StartAsync(
        string method,
        JObject? data,
        TimeSpan? timeout,
        CancellationToken token,
        RemoteDevice? device = null)
    {
        var duration = timeout ?? _socket.Options.ResponseTimeout;
        if (duration.TotalMilliseconds is < 1 or > int.MaxValue)
            throw new ArgumentOutOfRangeException(nameof(timeout));

        token.ThrowIfCancellationRequested();
        var id = Guid.NewGuid().ToString("N");
        var call = new Pending(
            method,
            new TaskCompletionSource<JObject>(TaskCreationOptions.RunContinuationsAsynchronously));
        var request = new JObject
        {
            ["t"] = "req",
            ["reqId"] = id,
            ["m"] = method
        };
        if (data != null) request["data"] = data;
        lock (_sync)
        {
            if (_detached) throw new AppDisconnectedException();
            if (device != null && GetDevice(device.SlotId) != device)
                throw new RemoteDeviceUnavailableException();
            _requests.Add(id, call);
        }

        try
        {
            await _socket.SendAsync(this, request, device, token).ConfigureAwait(false);
            return (id, AwaitReplyAsync(id, call, duration, token));
        }
        catch
        {
            lock (_sync)
            {
                _requests.Remove(id);
            }

            throw;
        }
    }

    private async Task<JObject> AwaitReplyAsync(
        string id,
        Pending pending,
        TimeSpan timeout,
        CancellationToken token)
    {
        try
        {
            using var timer = new CancellationTokenSource(timeout);
            await using var deadline = timer.Token.Register(() =>
                pending.Reply.TrySetException(new TimeoutException("V4 request timed out.")));
            await using var cancellation =
                token.Register(() => pending.Reply.TrySetCanceled(token));
            return await pending.Reply.Task.ConfigureAwait(false);
        }
        finally
        {
            lock (_sync)
            {
                _requests.Remove(id);
            }
        }
    }

    internal void Receive(JObject obj)
    {
        var type = V4.Rpc(obj);
        lock (_sync)
        {
            switch (type)
            {
                case RpcType.Ev:
                {
                    Apply(obj);
                    Events.Publish(obj);
                    break;
                }

                case RpcType.Resp
                    when _requests.TryGetValue(V4.Text(obj, "reqId"), out var call)
                    && !call.Reply.Task.IsCompleted:
                {
                    switch (call.Method, obj["result"])
                    {
                        case (_, _) when obj["error"] != null:
                        {
                            call.Reply.TrySetException(new RpcException(V4.Text(obj, "error")));
                            break;
                        }
                        case ("ping", { Type: JTokenType.Integer or JTokenType.String } ping):
                        {
                            call.Reply.TrySetResult(
                                new JObject
                                {
                                    ["timestamp"] = ping
                                });
                            break;
                        }
                        case ("devices.get", JObject result):
                        {
                            try
                            {
                                Apply(
                                    new JObject
                                    {
                                        ["ev"] = "devices.snapshot",
                                        ["devices"] = result["devices"]
                                    });
                            }
                            catch (ProtocolException error)
                            {
                                call.Reply.TrySetException(error);
                                throw;
                            }

                            call.Reply.TrySetResult(result);
                            break;
                        }
                        case (_, JObject result):
                        {
                            call.Reply.TrySetResult(result);
                            break;
                        }
                        default:
                        {
                            call.Reply.TrySetException(
                                new ProtocolException("Expected object result."));
                            break;
                        }
                    }

                    break;
                }
            }
        }
    }

    private void Apply(JObject obj)
    {
        var type = V4.Event(obj);
        if (type == AppEventType.SlotsPatch)
        {
            _revision++;
            foreach (var patch in V4.Objects(obj, "slots"))
                if (_devices.TryGetValue(V4.Text(patch, "slotId"), out var device))
                    device.Merge(patch, _revision);
            return;
        }

        if (type is not (AppEventType.DevicesSnapshot or AppEventType.DevicesPatch)) return;
        _revision++;
        var full = type == AppEventType.DevicesSnapshot;
        var incoming = V4.Objects(obj, full ? "devices" : "added", !full).ToArray();
        var added = new HashSet<string>();
        if (full)
        {
            var keep = new HashSet<string>(incoming.Select(i => V4.Text(i, "slotId")));
            foreach (var key in _order)
                if (!keep.Contains(key))
                    Remove(key);
            _order.Clear();
        }
        else if (obj["removed"] is JArray removed)
        {
            foreach (var item in removed)
                Remove((string)item!);
            _order.RemoveAll(slot => !_devices.ContainsKey(slot));
        }

        foreach (var item in incoming)
        {
            var slot = V4.Text(item, "slotId");
            var exists = _devices.TryGetValue(slot, out var device);
            if ((full || !exists) && added.Add(slot)) _order.Add(slot);
            if (device != null && device.Type == V4.Text(item, "type"))
            {
                device.Replace(item, _revision);
            }
            else
            {
                device?.Detach();
                _devices[slot] = new RemoteDevice(this, item, _revision);
            }
        }
    }

    private void Remove(string slot)
    {
        if (!_devices.Remove(slot, out var device)) return;
        device.Detach();
    }

    internal void Detach()
    {
        lock (_sync)
        {
            _detached = true;
            foreach (var device in _devices.Values) device.Detach();
            _devices.Clear();
            _order.Clear();
            foreach (var call in _requests.Values)
                call.Reply.TrySetException(new AppDisconnectedException());
            _requests.Clear();
            Events.Complete();
        }
    }

    private sealed record Pending(
        string Method,
        TaskCompletionSource<JObject> Reply);
}