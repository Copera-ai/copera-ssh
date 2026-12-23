using System.Runtime.CompilerServices;

namespace CoperaSSH.Ssh;

/// <summary>An append-only list whose readers get everything from the start, then what is added, until it is complete.</summary>
internal sealed class History<T>
{
    private readonly Lock _lock = new();
    private readonly List<T> _items = [];
    private TaskCompletionSource _changed = NewSignal();
    private bool _complete;

    internal IReadOnlyList<T> Items
    {
        get
        {
            lock (_lock)
            {
                return [.. _items];
            }
        }
    }

    internal void Add(T item, bool last = false)
    {
        TaskCompletionSource signal;
        lock (_lock)
        {
            if (_complete)
            {
                return;
            }

            _items.Add(item);
            _complete = last;
            (signal, _changed) = (_changed, NewSignal());
        }

        signal.SetResult();
    }

    internal void Complete()
    {
        lock (_lock)
        {
            _complete = true;
            _changed.TrySetResult();
        }
    }

    internal async IAsyncEnumerable<T> ReadAsync([EnumeratorCancellation] CancellationToken cancellationToken)
    {
        for (var next = 0; ;)
        {
            T[] added;
            bool complete;
            Task changed;
            lock (_lock)
            {
                added = [.. _items.Skip(next)];
                complete = _complete;
                changed = _changed.Task;
            }

            foreach (var item in added)
            {
                yield return item;
            }

            next += added.Length;
            if (complete)
            {
                yield break;
            }

            await changed.WaitAsync(cancellationToken).ConfigureAwait(false);
        }
    }

    private static TaskCompletionSource NewSignal() => new(TaskCreationOptions.RunContinuationsAsynchronously);
}
