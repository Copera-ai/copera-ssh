namespace CoperaSSH.Desktop;

/// <summary>Key work that takes seconds and cannot be interrupted: whoever waits for it can stop waiting.</summary>
internal static class SlowWork
{
    /// <summary>Runs it off this thread. After a cancellation its result, or its failure, is thrown away.</summary>
    /// <exception cref="OperationCanceledException">Also when it was cancelled just as the work ended.</exception>
    internal static async Task<T> RunAsync<T>(Func<T> work, CancellationToken cancellationToken)
    {
        var running = Task.Run(work, CancellationToken.None);
        try
        {
            var result = await running.WaitAsync(cancellationToken);
            cancellationToken.ThrowIfCancellationRequested();
            return result;
        }
        catch (OperationCanceledException)
        {
            _ = running.ContinueWith(
                late => late.Exception, CancellationToken.None, TaskContinuationOptions.OnlyOnFaulted, TaskScheduler.Default);
            throw;
        }
    }
}
