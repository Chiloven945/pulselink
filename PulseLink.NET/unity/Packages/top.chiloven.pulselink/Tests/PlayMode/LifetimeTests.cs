using System;
using System.Threading;
using System.Threading.Tasks;
using NUnit.Framework;
using UnityEngine;

namespace PulseLink.Unity.Tests
{
    public sealed class LifetimeTests
    {
        private sealed class Resource : IAsyncDisposable
        {
            public bool Released { get; private set; }

            public ValueTask DisposeAsync()
            {
                Released = true;
                return default;
            }
        }

        [Test]
        public async Task DisabledOwnerDisposesLateConnections()
        {
            var sceneObject = new GameObject("PulseLink test");
            try
            {
                var owner = sceneObject.AddComponent<PulseLinkLifetime>();
                Assert.IsFalse(owner.Token.IsCancellationRequested);
                var resource = new Resource();
                var pending = new TaskCompletionSource<Resource>();
                var owned = owner.OwnAsync(pending.Task, owner.Token);
                await owner.ShutdownAsync();
                pending.SetResult(resource);
                try
                {
                    await owned;
                    Assert.Fail("Late connection escaped the closed lifetime.");
                }
                catch (OperationCanceledException) { }
                Assert.IsTrue(resource.Released);
            }
            finally { UnityEngine.Object.DestroyImmediate(sceneObject); }
        }

        [Test]
        public void WorkerUpdatesWaitForTheOwner()
        {
            var dispatcher = new UnityEventDispatcher();
            var owner = Thread.CurrentThread.ManagedThreadId;
            var delivered = 0;
            Task.Run(() => dispatcher.Post(() => delivered = Thread.CurrentThread.ManagedThreadId))
                .GetAwaiter().GetResult();
            Assert.AreEqual(0, delivered);
            dispatcher.Drain();
            Assert.AreEqual(owner, delivered);
        }
    }
}
