using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using PulseLink;
using PulseLink.Patterns;
using PulseLink.Runtime;
using PulseLink.Testing;
using PulseLink.Transport;

internal static class PlaybackProfile
{
    public static async Task RunAsync(int seconds, CancellationToken token)
    {
        await using var central = new MockBluetooth();
        await using var session = await CoyoteV3Session.ConnectAsync(
            central,
            new DeviceId("profile"),
            token: token);
        var pattern = new PatternBuilder().Append(default, default).Build();
        await session.PlayAsync(pattern, 3, token);
        await session.SetIntensityAsync(Channel.A, default, token);

        var frames = seconds * 1000 / Pattern.FrameMilliseconds;
        var delays = new List<double>(frames);
        long skipped = 0;
        var measured = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        session.PlaybackTick += timing =>
        {
            skipped += timing.SkippedFrames;
            delays.Add(timing.Delay.TotalMilliseconds);
            if (delays.Count + skipped >= frames) measured.TrySetResult();
        };
        session.StateChanged += SlowSubscriber;
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(token);
        var collections =
            Enumerable.Range(0, GC.MaxGeneration + 1).Select(GC.CollectionCount).ToArray();
        var allocated = GC.GetTotalAllocatedBytes(true);
        var timer = Stopwatch.StartNew();
        var requests = RequestZerosAsync(session, stop.Token);
        try
        {
            await session.PlayAsync(pattern, frames, token);
            timer.Stop();
        }
        finally
        {
            await stop.CancelAsync();
            session.StateChanged -= SlowSubscriber;
        }

        var acknowledgements = await requests;
        await measured.Task.WaitAsync(TimeSpan.FromSeconds(2), token);
        var allocatedBytes = GC.GetTotalAllocatedBytes(true) - allocated;
        for (var generation = 0; generation < collections.Length; generation++)
            collections[generation] = GC.CollectionCount(generation) - collections[generation];

        delays.Sort();

        Console.WriteLine(
            JsonSerializer.Serialize(
                new
                {
                    os = RuntimeInformation.OSDescription,
                    architecture = RuntimeInformation.ProcessArchitecture.ToString(),
                    runtime = RuntimeInformation.FrameworkDescription,
                    seconds = timer.Elapsed.TotalSeconds,
                    frames,
                    skipped,
                    acknowledgements,
                    p50Ms = Percentile(0.50),
                    p95Ms = Percentile(0.95),
                    maxMs = delays[^1],
                    allocatedBytes,
                    collections
                }));
        return;

        double Percentile(double fraction)
        {
            return delays[(int)Math.Ceiling(fraction * delays.Count) - 1];
        }
    }

    private static void SlowSubscriber(CoyoteV3State state)
    {
        Thread.Sleep(150);
    }

    private static async Task<int> RequestZerosAsync(
        CoyoteV3Session session,
        CancellationToken token)
    {
        var count = 0;
        using var ticks = new PeriodicTimer(TimeSpan.FromMilliseconds(50));
        try
        {
            while (await ticks.WaitForNextTickAsync(token))
            {
                await session.SetIntensityAsync(Channel.A, default, token);
                count++;
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
        }

        return count;
    }
}