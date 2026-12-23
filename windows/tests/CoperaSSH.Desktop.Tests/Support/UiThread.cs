using System.Collections.Concurrent;

namespace CoperaSSH.Desktop.Tests;

/// <summary>
/// Runs an async test on one thread that pumps its own <see cref="SynchronizationContext"/>, as a UI thread does.
/// </summary>
internal sealed class UiThread : SynchronizationContext
{
    private readonly BlockingCollection<(SendOrPostCallback Callback, object? State)> _queue = [];

    /// <summary>
    /// Every test here holds a thread of the pool until it ends, and xUnit runs one per core: all that the pool has at once. The
    /// work the tests wait for would only get new ones, about one each half a second.
    /// </summary>
    static UiThread()
    {
        ThreadPool.GetMinThreads(out var workers, out var ports);
        ThreadPool.SetMinThreads(Math.Max(workers, 64), ports);
    }

    internal static void Run(Func<Task> test)
    {
        var previous = Current;
        var thread = new UiThread();
        SetSynchronizationContext(thread);
        try
        {
            var task = test();
            task.ContinueWith(_ => thread._queue.CompleteAdding(), TaskScheduler.Default);
            foreach (var (callback, state) in thread._queue.GetConsumingEnumerable())
            {
                callback(state);
            }

            task.GetAwaiter().GetResult();
        }
        finally
        {
            SetSynchronizationContext(previous);
        }
    }

    /// <summary>Polls until the condition holds; fails after a minute: only a wait that would never end takes that long, also on a busy PC.</summary>
    internal static async Task Until(Func<bool> condition)
    {
        var deadline = Environment.TickCount64 + 60_000;
        while (!condition())
        {
            Assert.True(Environment.TickCount64 < deadline, "timed out");
            await Task.Delay(5);
        }
    }

    public override void Post(SendOrPostCallback d, object? state)
    {
        try
        {
            _queue.Add((d, state));
        }
        catch (InvalidOperationException)
        {
            // The test ended; what a connection still has to say has no one to hear it.
        }
    }
}
