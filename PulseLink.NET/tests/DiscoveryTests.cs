using System.Runtime.CompilerServices;
using PulseLink.Testing;

namespace PulseLink.Tests;

[TestClass]
public sealed class DiscoveryTests
{
    private static readonly DeviceProfile Profile = DeviceProfiles.CoyoteV3;
    private static readonly Advertisement Named = new(new DeviceId("named"), Profile.Name, []);

    private static readonly Advertisement Candidate = new(
        new DeviceId("hidden"),
        null,
        [Profile.Service]);

    public TestContext TestContext { get; set; }

    [TestMethod]
    public async Task LiveScanPromotesCandidatesAndReleasesTheScanner()
    {
        var source = new LiveCentral();
        await using var client = new PulseLinkClient(source);
        for (var attempt = 0; attempt < 2; attempt++)
        {
            using var stop =
                CancellationTokenSource.CreateLinkedTokenSource(TestContext.CancellationToken);
            await using var scan =
                client.WatchAsync(Profile, stop.Token).GetAsyncEnumerator(stop.Token);
            Assert.IsTrue(await scan.MoveNextAsync());
            Assert.AreEqual(Named.Id, scan.Current.Id);
            Assert.IsTrue(await scan.MoveNextAsync());
            Assert.IsTrue(scan.Current.IsCandidate);
            Assert.IsTrue(await scan.MoveNextAsync());
            Assert.AreEqual(Candidate.Id, scan.Current.Id);
            Assert.IsFalse(scan.Current.IsCandidate);
            Assert.AreEqual(Profile.Name, scan.Current.Name);
            var pending = scan.MoveNextAsync().AsTask();
            Assert.IsFalse(pending.IsCompleted);
            stop.Cancel();
            await Assert.ThrowsAsync<OperationCanceledException>(() => pending);
            Assert.IsFalse(source.Active);
        }
    }

    [TestMethod]
    public async Task BatchWatchScansServicesEvenAfterFindingNamedDevices()
    {
        var central = new MockBluetooth(
            Named,
            Candidate,
            Candidate with
            {
                Name = DeviceProfiles.Civet.Name
            });
        await using var client = new PulseLinkClient(central);
        await using var scan =
            client
                .WatchAsync(Profile, TestContext.CancellationToken)
                .GetAsyncEnumerator(TestContext.CancellationToken);
        Assert.IsTrue(await scan.MoveNextAsync());
        Assert.AreEqual(Named.Id, scan.Current.Id);
        Assert.IsTrue(await scan.MoveNextAsync());
        Assert.IsTrue(scan.Current.IsCandidate);
        Assert.HasCount(2, central.Scans);
    }

    [TestMethod]
    public async Task BreakingEnumerationReleasesNativeScanBeforePollingFallback()
    {
        var source = new LiveCentral();
        await using var client = new PulseLinkClient(source);
        await foreach (var item in client.WatchAsync(Profile, TestContext.CancellationToken))
        {
            Assert.IsTrue(source.Active);
            Assert.AreEqual(Named.Id, item.Id);
            break;
        }

        Assert.IsFalse(source.Active);
        source.Supported = false;
        await using var scan =
            client
                .WatchAsync(Profile, TestContext.CancellationToken)
                .GetAsyncEnumerator(TestContext.CancellationToken);
        Assert.IsTrue(await scan.MoveNextAsync());
        Assert.AreEqual(Candidate.Id, scan.Current.Id);
        Assert.IsFalse(source.Active);
    }

    private sealed class LiveCentral : IBluetoothCentral, IAdvertisementSource
    {
        public bool Active { get; private set; }
        public bool Supported { get; set; } = true;

        public async IAsyncEnumerable<Advertisement> WatchAdvertisementsAsync(
            [EnumeratorCancellation] CancellationToken token)
        {
            Assert.IsFalse(Active);
            Active = true;
            try
            {
                if (!Supported) throw new NotSupportedException();
                yield return Named;
                yield return Named;
                yield return Candidate with
                {
                    Name = DeviceProfiles.Civet.Name
                };
                yield return Candidate;
                yield return Candidate with
                {
                    Name = Profile.Name
                };
                yield return Candidate;
                await Task.Delay(Timeout.Infinite, token);
            }
            finally
            {
                Active = false;
            }
        }

        public Task<IReadOnlyList<Advertisement>> ScanAsync(
            ScanFilter filter,
            TimeSpan duration,
            CancellationToken token)
        {
            Assert.IsFalse(Active);
            return Task.FromResult<IReadOnlyList<Advertisement>>([Candidate]);
        }

        public Task<IGattConnection> ConnectAsync(DeviceId device, CancellationToken token)
        {
            throw new NotSupportedException();
        }

        public ValueTask DisposeAsync()
        {
            return default;
        }
    }
}