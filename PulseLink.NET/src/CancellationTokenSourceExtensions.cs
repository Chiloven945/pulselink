namespace PulseLink;

internal static class CancellationTokenSourceExtensions
{
    extension(CancellationTokenSource source)
    {
        internal Task CancelAsync()
        {
            source.Cancel();
            return Task.CompletedTask;
        }
    }
}