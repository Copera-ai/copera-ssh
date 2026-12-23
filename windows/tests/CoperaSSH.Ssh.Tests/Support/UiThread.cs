using System.Collections.Concurrent;

namespace CoperaSSH.Ssh.Tests;

/// <summary>
/// Runs an async test on one thread that pumps its own <see cref="SynchronizationContext"/>, as a UI thread does.
/// </summary>
internal sealed class UiThread : SynchronizationContext
{
    private readonly BlockingCollection<(SendOrPostCallback Callback, object? State)> _queue = [];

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

    /// <summary>Polls until the condition holds; fails after 5 seconds.</summary>
    internal static async Task Until(Func<bool> condition)
    {
        var deadline = Environment.TickCount64 + 5000;
        while (!condition())
        {
            Assert.True(Environment.TickCount64 < deadline, "timed out");
            await Task.Delay(5);
        }
    }

    public override void Post(SendOrPostCallback d, object? state)
    {
        if (!_queue.IsAddingCompleted)
        {
            _queue.Add((d, state));
        }
    }
}
