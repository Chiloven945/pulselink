using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using UnityEngine;

namespace PulseLink.Unity
{
    [DisallowMultipleComponent]
    public sealed class PulseLinkLifetime : MonoBehaviour
    {
        private readonly Stack<IAsyncDisposable> resources = new Stack<IAsyncDisposable>();
        private CancellationTokenSource lifetime;
        private Task shutdown = Task.CompletedTask;
        private UnityEventDispatcher dispatcher;

        public CancellationToken Token => lifetime?.Token ?? new CancellationToken(true);

        private void OnEnable()
        {
            dispatcher = new UnityEventDispatcher();
            lifetime = new CancellationTokenSource();
        }

        public Action<Action> CaptureDispatcher()
        {
            var current = dispatcher;
            var token = Token;
            return callback =>
            {
                if (!token.IsCancellationRequested) current.Post(() =>
                {
                    if (!token.IsCancellationRequested) callback();
                });
            };
        }

        public async Task<T> OwnAsync<T>(Task<T> pending, CancellationToken token) where T : IAsyncDisposable
        {
            var resource = await pending;
            if (token.IsCancellationRequested || token != Token)
            {
                await resource.DisposeAsync();
                throw new OperationCanceledException(token);
            }
            resources.Push(resource);
            return resource;
        }

        public Task ShutdownAsync()
        {
            if (lifetime == null) return shutdown;
            var old = lifetime;
            lifetime = null;
            var owned = resources.ToArray();
            resources.Clear();
            old.Cancel();
            old.Dispose();
            return shutdown = ReleaseAsync(owned, shutdown);
        }

        private static async Task ReleaseAsync(IAsyncDisposable[] owned, Task previous)
        {
            foreach (var resource in owned)
            {
                try { await resource.DisposeAsync(); }
                catch (Exception error) { Debug.LogException(error); }
            }
            await previous;
        }

        private void Update() => dispatcher.Drain();
        private void OnDisable() => _ = ShutdownAsync();
        private void OnDestroy() => _ = ShutdownAsync();
        private void OnApplicationQuit() => _ = ShutdownAsync();

        private void OnApplicationPause(bool paused)
        {
            if (paused) _ = ShutdownAsync();
            else if (lifetime == null && isActiveAndEnabled) OnEnable();
        }
    }
}
