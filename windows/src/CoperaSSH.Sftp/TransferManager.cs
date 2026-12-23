using System.Diagnostics.CodeAnalysis;
using System.Runtime.CompilerServices;
using System.Threading.Channels;

namespace CoperaSSH.Sftp;

/// <summary>
/// Copies files and folders between this PC and servers, in any combination. A few items run at the same time; the files
/// of a folder go one after another. Safe to use from any thread.
/// </summary>
public sealed partial class TransferManager : IAsyncDisposable
{
    private readonly TransferOptions _options;
    private readonly ConflictHandler? _askConflict;
    private readonly Lock _lock = new();
    private readonly List<Job> _jobs = [];
    private readonly List<Channel<TransferProgress>> _readers = [];

    /// <summary>One conflict at a time, so that an answer for all reaches the ones that wait.</summary>
    private readonly SemaphoreSlim _choosing = new(1);
    private (ConflictResolution Resolution, TransferConflict Question)? _answerForAll;

    /// <param name="askConflict">Without it, a taken destination is a failure.</param>
    /// <param name="options">The defaults suit the app.</param>
    public TransferManager(ConflictHandler? askConflict = null, TransferOptions? options = null)
    {
        _askConflict = askConflict;
        _options = options ?? new TransferOptions();
    }

    /// <summary>Every transfer, in the order it was added.</summary>
    public IReadOnlyList<TransferProgress> Transfers
    {
        get
        {
            lock (_lock)
            {
                return [.. _jobs.Select(job => job.Progress)];
            }
        }
    }

    public Guid Enqueue(TransferRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);
        var name = request.Source.GetName(request.SourcePath);
        lock (_lock)
        {
            var job = new Job(new TransferProgress { Request = request, Name = name, DestinationPath = request.DestinationDirectory });
            _jobs.Add(job);
            Publish(job.Progress);
            StartNext();
            return job.Progress.Id;
        }
    }

    /// <summary>A half-written file is removed.</summary>
    public void Cancel(Guid id)
    {
        lock (_lock)
        {
            if (_jobs.Find(job => job.Progress.Id == id) is { Progress.IsFinished: false } job)
            {
                job.Cancel();
                if (job.Progress.State == TransferState.Queued)
                {
                    Change(job, progress => progress with { State = TransferState.Cancelled });
                }
            }
        }
    }

    public void CancelAll()
    {
        foreach (var transfer in Transfers)
        {
            Cancel(transfer.Id);
        }
    }

    public void RemoveFinished()
    {
        lock (_lock)
        {
            _jobs.RemoveAll(job => job.Progress.IsFinished);
        }
    }

    /// <summary>The state of every transfer now, then each change. Read it on the UI thread to update the list.</summary>
    public async IAsyncEnumerable<TransferProgress> ReadUpdatesAsync(
        [EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        var channel = Channel.CreateUnbounded<TransferProgress>();
        lock (_lock)
        {
            foreach (var job in _jobs)
            {
                channel.Writer.TryWrite(job.Progress);
            }

            _readers.Add(channel);
        }

        try
        {
            await foreach (var progress in channel.Reader.ReadAllAsync(cancellationToken).ConfigureAwait(false))
            {
                yield return progress;
            }
        }
        finally
        {
            lock (_lock)
            {
                _readers.Remove(channel);
            }
        }
    }

    /// <summary>Waits for a transfer to finish. <c>null</c> for one that was removed.</summary>
    public async Task<TransferProgress?> WaitAsync(Guid id, CancellationToken cancellationToken = default)
    {
        Job? job;
        lock (_lock)
        {
            job = _jobs.Find(candidate => candidate.Progress.Id == id);
        }

        return job is null ? null : await job.Finished.WaitAsync(cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Cancels everything and waits until it stopped.</summary>
    public async ValueTask DisposeAsync()
    {
        CancelAll();
        Job[] jobs;
        lock (_lock)
        {
            jobs = [.. _jobs];
        }

        await Task.WhenAll(jobs.Select(job => job.Finished)).ConfigureAwait(false);
        lock (_lock)
        {
            _readers.ForEach(reader => reader.Writer.TryComplete());
        }
    }

    /// <summary>Call with the lock held.</summary>
    private void StartNext()
    {
        var free = _options.MaxConcurrent - _jobs.Count(job => job.Progress.State == TransferState.Running);
        foreach (var job in _jobs.Where(job => job.Progress.State == TransferState.Queued).Take(Math.Max(0, free)).ToList())
        {
            Change(job, progress => progress with { State = TransferState.Running });
            _ = Task.Run(() => RunAsync(job));
        }
    }

    private void Update(Job job, Func<TransferProgress, TransferProgress> change)
    {
        lock (_lock)
        {
            Change(job, change);
        }
    }

    /// <summary>Call with the lock held.</summary>
    private void Change(Job job, Func<TransferProgress, TransferProgress> change)
    {
        job.Progress = change(job.Progress);
        Publish(job.Progress);
        if (job.Progress.IsFinished)
        {
            job.Finish();
            StartNext();
        }
    }

    private void Publish(TransferProgress progress) => _readers.ForEach(reader => reader.Writer.TryWrite(progress));

    [SuppressMessage("Reliability", "CA1001", Justification = "A token source without a timer or a wait handle holds nothing to release.")]
    private sealed class Job(TransferProgress progress)
    {
        private readonly CancellationTokenSource _cancel = new();
        private readonly TaskCompletionSource<TransferProgress> _finished = new(TaskCreationOptions.RunContinuationsAsynchronously);

        internal TransferProgress Progress { get; set; } = progress;

        internal TransferMeter Meter { get; } = new();

        internal CancellationToken Token => _cancel.Token;

        internal Task<TransferProgress> Finished => _finished.Task;

        internal void Cancel() => _cancel.CancelAsync();

        internal void Finish() => _finished.TrySetResult(Progress);
    }
}
