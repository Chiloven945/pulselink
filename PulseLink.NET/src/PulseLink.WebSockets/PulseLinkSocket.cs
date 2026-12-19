using System.Net.WebSockets;
using System.Text;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
using PulseLink.WebSockets.Protocol;

namespace PulseLink.WebSockets;

public class PulseLinkSocketException(string message)
    : PulseLinkException(message);

public sealed class RpcException(string code)
    : PulseLinkSocketException($"Remote request failed ({code}).")
{
    public string Code => code;
}

public sealed class AppDisconnectedException()
    : PulseLinkSocketException("App disconnected.");

public sealed class RemoteDeviceUnavailableException()
    : PulseLinkSocketException("Device slot is no longer available.");

public sealed record SocketOptions
{
    public TimeSpan ResponseTimeout { get; init; } = TimeSpan.FromSeconds(8);
    public int MaxMessageBytes { get; init; } = 1024 * 1024;
}

public sealed class PulseLinkSocket : IAsyncDisposable
{
    private static readonly UTF8Encoding Utf8 = new(false, true);

    private readonly byte[] _buffer;
    private readonly Dictionary<string, AppClient> _clients = [];
    private readonly Uri _endpoint;
    private readonly CancellationTokenSource _lifetime = new();
    private readonly SemaphoreSlim _sends = new(1, 1);
    private readonly WebSocket _socket;
    private readonly Lock _sync = new();

    private TaskCompletionSource<AppClient> _attached = NewWaiter();
    private Task? _disposal;
    private string? _targetId;

    private PulseLinkSocket(
        WebSocket socket,
        Uri endpoint,
        SocketOptions options,
        string id,
        byte[] buffer)
    {
        _socket = socket;
        _endpoint = endpoint;
        _buffer = buffer;
        Options = options;
        _targetId = id;
        Completion = ReceiveLoopAsync();
    }

    internal SocketOptions Options { get; }
    public EventStream<AppClient> AppAttached { get; } = new();
    public EventStream<AppClient> AppDisconnected { get; } = new();
    public EventStream<ProtocolException> ProtocolErrors { get; } = new();
    public EventStream<JObject> UnknownFrames { get; } = new();
    public Exception? LastError { get; private set; }
    public WebSocketCloseStatus? CloseStatus => _socket.CloseStatus;
    public Task Completion { get; }
    public WebSocketState State => _socket.State;

    public IReadOnlyList<AppClient> Apps
    {
        get
        {
            lock (_sync)
            {
                return [.. _clients.Values];
            }
        }
    }

    /// <summary>Pairing credential for the current connection. Display only in the pairing UI.</summary>
    public string TargetId
    {
        get
        {
            lock (_sync)
            {
                return _targetId
                    ?? throw new PulseLinkSocketException("Controller disconnected.");
            }
        }
    }

    public ValueTask DisposeAsync()
    {
        lock (_sync)
        {
            return new ValueTask(_disposal ??= CloseAsync());
        }
    }

    public AppClient? FindApp(string clientId)
    {
        lock (_sync)
        {
            return _clients.GetValueOrDefault(clientId);
        }
    }

    private static TaskCompletionSource<AppClient> NewWaiter()
    {
        return new TaskCompletionSource<AppClient>(
            TaskCreationOptions.RunContinuationsAsynchronously);
    }

    public static Task<PulseLinkSocket> ConnectAsync(
        Uri endpoint,
        CancellationToken token = default)
    {
        return ConnectAsync(endpoint, new SocketOptions(), token);
    }

    public static async Task<PulseLinkSocket> ConnectAsync(
        Uri endpoint,
        SocketOptions options,
        CancellationToken token = default)
    {
        var socket = new ClientWebSocket();
        try
        {
            if (endpoint.Scheme is not ("ws" or "wss")
                || endpoint
                    .Query.TrimStart('?')
                    .Split('&')
                    .Any(part =>
                        Uri.UnescapeDataString(part.Split('=')[0]) == "tid"))
                throw new ArgumentException(
                    "Use a controller WebSocket endpoint without a pairing credential.",
                    nameof(endpoint));

            await socket.ConnectAsync(endpoint, token).ConfigureAwait(false);
            return await AttachAsync(socket, endpoint, options, token).ConfigureAwait(false);
        }
        catch
        {
            socket.Dispose();
            throw;
        }
    }

    /// <summary>Takes ownership of an open WebSocket after reading a valid controller hello.</summary>
    public static async Task<PulseLinkSocket> AttachAsync(
        WebSocket socket,
        Uri endpoint,
        SocketOptions options,
        CancellationToken token = default)
    {
        if (options.MaxMessageBytes <= 0
            || options.ResponseTimeout.TotalMilliseconds is < 1 or > int.MaxValue)
            throw new ArgumentOutOfRangeException(nameof(options));

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(options.ResponseTimeout);
        var buffer = new byte[8192];
        var hello = await ReadAsync(socket, buffer, options.MaxMessageBytes, timeout.Token)
            .ConfigureAwait(false);
        return hello == null || V4.Relay(hello) != RelayType.Hello
            ? throw new ProtocolException("Expected controller hello.")
            : new PulseLinkSocket(socket, endpoint, options, V4.Text(hello, "clientId"), buffer);
    }

    public Uri GetPairingUri()
    {
        var uri = new UriBuilder(_endpoint);
        var query = uri.Query.TrimStart('?');
        uri.Query = $"{(query.Length == 0 ? "" : $"{query}&")}tid={Uri.EscapeDataString(TargetId)}";
        return uri.Uri;
    }

    public Uri GetQrUri()
    {
        return new Uri(
            $"https://dungeon-lab.cn/s/?v=1&action=socket&url={Uri.EscapeDataString(GetPairingUri().AbsoluteUri)}");
    }

    public async Task<AppClient> WaitForAppAsync(CancellationToken token = default)
    {
        Task<AppClient> wait;
        lock (_sync)
        {
            if (_targetId == null)
                throw new PulseLinkSocketException("Controller disconnected.");
            if (_clients.Count != 0)
                return _clients.Values.First();
            wait = _attached.Task;
        }

        var cancel =
            new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        await using var registration = token.Register(() => cancel.TrySetResult(true));
        await Task.WhenAny(wait, cancel.Task).ConfigureAwait(false);
        token.ThrowIfCancellationRequested();
        return await wait.ConfigureAwait(false);
    }

    private static async Task<JObject?> ReadAsync(
        WebSocket socket,
        byte[] buffer,
        int maxBytes,
        CancellationToken token)
    {
        using var message = new MemoryStream();
        while (true)
        {
            var result = await socket
                .ReceiveAsync(new ArraySegment<byte>(buffer), token)
                .ConfigureAwait(false);
            if (result.MessageType == WebSocketMessageType.Close)
                return null;
            if (result.MessageType != WebSocketMessageType.Text
                || message.Length + result.Count > maxBytes)
                throw new ProtocolException("Expected a bounded text message.");
            message.Write(buffer, 0, result.Count);
            if (result.EndOfMessage)
                return V4.Parse(Utf8.GetString(message.GetBuffer(), 0, (int)message.Length));
        }
    }

    private async Task ReceiveLoopAsync()
    {
        try
        {
            while (
                await ReadAsync(_socket, _buffer, Options.MaxMessageBytes, _lifetime.Token)
                    .ConfigureAwait(false) is { } frame)
            {
                var type = V4.Relay(frame);
                switch (type)
                {
                    case RelayType.IdleTimeout:
                    {
                        throw new PulseLinkSocketException("Relay idle timeout.");
                    }
                    case RelayType.Error:
                    {
                        throw new PulseLinkSocketException("Relay returned an error.");
                    }
                    case RelayType.Unknown:
                    {
                        UnknownFrames.Publish(frame);
                        continue;
                    }
                    case RelayType.ClientAttached
                        or RelayType.ClientDisconnected
                        or RelayType.Message:
                    {
                        var id = V4.Text(frame, "clientId");
                        lock (_sync)
                        {
                            switch (type)
                            {
                                case RelayType.ClientAttached when !_clients.ContainsKey(id):
                                {
                                    var app = new AppClient(this, id);
                                    _clients.Add(id, app);
                                    _attached.TrySetResult(app);
                                    _attached = NewWaiter();
                                    AppAttached.Publish(app);
                                    break;
                                }
                                case RelayType.ClientDisconnected
                                    when _clients.Remove(id, out var previous):
                                {
                                    previous.Detach();
                                    AppDisconnected.Publish(previous);
                                    break;
                                }
                                case RelayType.Message
                                    when _clients.TryGetValue(id, out var client):
                                {
                                    try
                                    {
                                        client.Receive((JObject)frame["data"]!);
                                    }
                                    catch (ProtocolException error)
                                    {
                                        ProtocolErrors.Publish(error);
                                    }

                                    break;
                                }
                            }
                        }

                        break;
                    }
                }
            }
        }
        catch (Exception error)
        {
            if (!_lifetime.IsCancellationRequested)
                LastError = error;
        }
        finally
        {
            await _lifetime.CancelAsync();
            lock (_sync)
            {
                _targetId = null;
                _attached.TrySetCanceled();
                foreach (var client in _clients.Values)
                {
                    client.Detach();
                    AppDisconnected.Publish(client);
                }

                _clients.Clear();
                AppAttached.Complete();
                AppDisconnected.Complete();
                UnknownFrames.Complete();
                ProtocolErrors.Complete();
            }
        }
    }


    internal async Task SendAsync(
        AppClient app,
        JObject request,
        RemoteDevice? device,
        CancellationToken token)
    {
        var frame = new JObject
        {
            ["type"] = "message",
            ["clientId"] = app.ClientId,
            ["data"] = request
        };
        var data = Utf8.GetBytes(frame.ToString(Formatting.None));
        if (data.Length > Options.MaxMessageBytes)
            throw new ProtocolException("Message too large.");

        await _sends.WaitAsync(token).ConfigureAwait(false);
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(_lifetime.Token);
            timeout.CancelAfter(Options.ResponseTimeout);
            Task write;
            lock (_sync)
            {
                if (!_clients.TryGetValue(app.ClientId, out var found) || found != app)
                    throw new AppDisconnectedException();
                if (device != null && app.GetDevice(device.SlotId) != device)
                    throw new RemoteDeviceUnavailableException();

                token.ThrowIfCancellationRequested();
                write = _socket.SendAsync(
                    new ArraySegment<byte>(data),
                    WebSocketMessageType.Text,
                    true,
                    timeout.Token);
            }

            await write.ConfigureAwait(false);
        }
        finally
        {
            _sends.Release();
        }
    }

    private async Task CloseAsync()
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(1));
        try
        {
            await _sends.WaitAsync(timeout.Token).ConfigureAwait(false);
            try
            {
                if (_socket.State is WebSocketState.Open or WebSocketState.CloseReceived)
                    await _socket
                        .CloseOutputAsync(
                            WebSocketCloseStatus.NormalClosure,
                            "Closing",
                            timeout.Token)
                        .ConfigureAwait(false);
            }
            finally
            {
                _sends.Release();
            }
        }
        catch (Exception error) when (
            error is WebSocketException
                or OperationCanceledException
                or ObjectDisposedException)
        {
            LastError ??= error;
        }

        await _lifetime.CancelAsync();
        try
        {
            await Completion.ConfigureAwait(false);
        }
        finally
        {
            _socket.Dispose();
            _lifetime.Dispose();
        }
    }
}