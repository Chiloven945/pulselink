using System;
using System.Collections.Concurrent;
using System.Threading;

namespace PulseLink.Unity
{
    public sealed class UnityEventDispatcher
    {
        private readonly ConcurrentQueue<Action> queue = new ConcurrentQueue<Action>();
        private readonly int thread = Thread.CurrentThread.ManagedThreadId;

        public void Post(Action callback) => queue.Enqueue(callback ?? throw new ArgumentNullException(nameof(callback)));

        public void Drain(int limit = 64)
        {
            if (Thread.CurrentThread.ManagedThreadId != thread)
                throw new InvalidOperationException("Drain on the owning thread.");
            while (limit-- > 0 && queue.TryDequeue(out var callback)) callback();
        }
    }
}
