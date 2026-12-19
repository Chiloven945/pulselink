using System.Diagnostics;
using System.Runtime.CompilerServices;
using PulseLink.Devices;
using PulseLink.Runtime;
using PulseLink.Transport;

namespace PulseLink;

/// <summary>Owns the central. Dispose sessions before disposing the client.</summary>
public sealed class PulseLinkClient(IBluetoothCentral central) : IAsyncDisposable
{
    public ValueTask DisposeAsync()
    {
        return central.DisposeAsync();
    }

    public Task<IReadOnlyList<DiscoveredDevice>> ScanAsync(
        TimeSpan duration,
        CancellationToken token = default)
    {
        return ScanAsync(null, duration, token);
    }

    public async Task<IReadOnlyList<DiscoveredDevice>> ScanAsync(
        DeviceProfile? profile,
        TimeSpan duration,
        CancellationToken token = default)
    {
        var found = new Dictionary<DeviceId, DiscoveredDevice>();

        await Scan(new ScanFilter(profile?.Name)).ConfigureAwait(false);
        if (found.Count == 0 && profile == DeviceProfiles.CoyoteV3)
            await Scan(new ScanFilter(Service: profile.Service)).ConfigureAwait(false);
        return [.. found.Values];

        async Task Scan(ScanFilter filter)
        {
            foreach (
                var advertisement in await central
                    .ScanAsync(filter, duration, token)
                    .ConfigureAwait(false))
                if (filter.Matches(advertisement)
                    && DeviceProfiles.Identify(advertisement, profile) is { } device)
                    found[device.Id] = device;
        }
    }

    public async IAsyncEnumerable<DiscoveredDevice> DiscoverAsync(
        DeviceProfile? profile = null,
        [EnumeratorCancellation] CancellationToken token = default)
    {
        while (!token.IsCancellationRequested)
        {
            var batch = await ScanAsync(profile, TimeSpan.FromSeconds(2), token)
                .ConfigureAwait(false);
            foreach (var device in batch) yield return device;
        }
    }

    /// <summary>
    /// Reports new and changed identities. Select a profile to include anonymous V3
    /// candidates.
    /// </summary>
    public async IAsyncEnumerable<DiscoveredDevice> WatchAsync(
        DeviceProfile? profile = null,
        [EnumeratorCancellation] CancellationToken token = default)
    {
        var seen = new Dictionary<DeviceId, DiscoveredDevice>();
        await foreach (var packet in AdvertisementsAsync(profile, token).ConfigureAwait(false))
        {
            token.ThrowIfCancellationRequested();
            var device = DeviceProfiles.Identify(packet, profile);
            if (device == null) continue;
            if (seen.TryGetValue(device.Id, out var prior)
                && (device == prior || (!prior.IsCandidate && device.IsCandidate))) continue;
            seen[device.Id] = device;
            yield return device;
        }
    }

    private async IAsyncEnumerable<Advertisement> AdvertisementsAsync(
        DeviceProfile? profile,
        [EnumeratorCancellation] CancellationToken token)
    {
        if (central is IAdvertisementSource source && OpenStream(source, token) is { } live)
        {
            await using var stream = live;
            while (true)
            {
                try
                {
                    if (!await stream.MoveNextAsync().ConfigureAwait(false)) yield break;
                }
                catch (NotSupportedException)
                {
                    break;
                }

                yield return stream.Current;
            }
        }

        var filters = new List<ScanFilter>
        {
            new(profile?.Name)
        };
        if (profile == DeviceProfiles.CoyoteV3)
            filters.Add(new ScanFilter(Service: profile.Service));
        var window = TimeSpan.FromSeconds(2);
        while (true)
        {
            var elapsed = Stopwatch.StartNew();
            foreach (var filter in filters)
            {
                token.ThrowIfCancellationRequested();
                var batch = await central.ScanAsync(filter, window, token).ConfigureAwait(false);
                foreach (var packet in batch)
                    if (filter.Matches(packet))
                        yield return packet;
            }

            var remaining = window - elapsed.Elapsed;
            if (remaining > TimeSpan.Zero) await Task.Delay(remaining, token).ConfigureAwait(false);
        }
    }

    private static IAsyncEnumerator<Advertisement>? OpenStream(
        IAdvertisementSource source,
        CancellationToken token)
    {
        try
        {
            return source.WatchAdvertisementsAsync(token).GetAsyncEnumerator(token);
        }
        catch (NotSupportedException)
        {
            return null;
        }
    }

    public Task<CoyoteV3Session> ConnectCoyoteV3Async(
        DiscoveredDevice device,
        CoyoteV3Options? options = null,
        CancellationToken token = default)
    {
        return device.Kind != DeviceKind.CoyoteV3
            ? throw new ArgumentException("Expected Coyote V3.", nameof(device))
            : CoyoteV3Session.ConnectAsync(central, device.Id, options, token: token);
    }

    public async Task<IDeviceSession> ConnectAsync(
        DiscoveredDevice device,
        CancellationToken token = default)
    {
        return device.Kind switch
        {
            DeviceKind.CoyoteV3
                => await ConnectCoyoteV3Async(device, token: token)
                    .ConfigureAwait(false),
            < DeviceKind.CoyoteV2 or > DeviceKind.Opossum
                => throw new ArgumentException(
                    "Unknown device.",
                    nameof(device)),
            _
                => await DeviceSession
                    .ConnectAsync(
                        await central.ConnectAsync(device.Id, token).ConfigureAwait(false),
                        device.Kind,
                        token)
                    .ConfigureAwait(false)
        };
    }
}