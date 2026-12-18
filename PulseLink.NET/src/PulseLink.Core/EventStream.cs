using System.Diagnostics;
using System.Runtime.CompilerServices;

namespace PulseLink;

/// <summary>
/// Delivers ordered events outside producer locks. A slow reader retains the most
/// recent 64 updates.
/// </summary>
public sealed class EventStream<T>
{
    private readonly Queue<T> _notifications = new();
    private readonly HashSet<Reader> _readers = [];
    private readonly Lock _sync = new();
    private bool _complete;
    private bool _dispatching;
    public event Action<T>? Received;

    public void Publish(T item)
    {
        lock (_sync)
        {
            if (_complete)
                return;
            foreach (var reader in _readers)
                reader.Push(item);
            if (Received == null)
                return;
            if (_notifications.Count == 64)
                _notifications.Dequeue();
            _notifications.Enqueue(item);
            if (_dispatching)
                return;
            _dispatching = true;
            _ = Task.Run(Dispatch);
        }
    }

    private void Dispatch()
    {
        while (true)
        {
            T value;
            lock (_sync)
            {
                if (_notifications.Count == 0)
                {
                    _dispatching = false;
                    return;
                }

                value = _notifications.Dequeue();
            }

            var handlers = Received;
            if (handlers == null) continue;
            foreach (Action<T> handler in handlers.GetInvocationList())
                try
                {
                    handler(value);
                }
                catch (Exception error)
                {
                    Trace.TraceError("Event handler failed: {0}", error.GetType().Name);
                }
        }
    }

    public void Complete()
    {
        lock (_sync)
        {
            if (_complete)
                return;

            _complete = true;
            foreach (var reader in _readers)
                reader.Signal.Release();
        }
    }

    public async IAsyncEnumerable<T> ReadAsync(
        [EnumeratorCancellation] CancellationToken token = default)
    {
        using var reader = new Reader();
        lock (_sync)
        {
            if (_complete) yield break;
            _readers.Add(reader);
        }

        try
        {
            while (true)
            {
                await reader.Signal.WaitAsync(token).ConfigureAwait(false);
                T current;
                lock (_sync)
                {
                    if (reader.Items.Count == 0) yield break;
                    current = reader.Items.Dequeue();
                }

                yield return current;
            }
        }
        finally
        {
            lock (_sync)
            {
                _readers.Remove(reader);
            }
        }
    }

    private sealed class Reader : IDisposable
    {
        internal readonly Queue<T> Items = new();
        internal readonly SemaphoreSlim Signal = new(0);

        public void Dispose()
        {
            Signal.Dispose();
        }

        internal void Push(T item)
        {
            if (Items.Count == 64) Items.Dequeue();
            else Signal.Release();
            Items.Enqueue(item);
        }
    }
}