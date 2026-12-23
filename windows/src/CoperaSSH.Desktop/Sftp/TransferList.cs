using System.Collections.ObjectModel;
using CoperaSSH.Core;
using CoperaSSH.Sftp;

namespace CoperaSSH.Desktop;

/// <summary>One line of the transfer panel.</summary>
public sealed class TransferRow : ObservableObject
{
    internal TransferRow(TransferProgress progress) => Progress = progress;

    public TransferProgress Progress { get; private set; }

    public string Name => Progress.Name;

    public string Destination => $"to {Progress.DestinationPath}";

    public string Status => FileText.Status(Progress);

    public double Percent => Progress.Fraction * 100;

    public bool IsFailed => Progress.State == TransferState.Failed;

    public bool IsFinished => Progress.IsFinished;

    internal void Update(TransferProgress progress)
    {
        Progress = progress;
        RaisePropertyChanged("");
    }
}

/// <summary>
/// The transfers of both panes, newest first, and the question about names that are taken. Create and use it on the UI
/// thread.
/// </summary>
public sealed class TransferList : ObservableObject, IAsyncDisposable
{
    private static readonly TimeSpan StopTimeout = TimeSpan.FromSeconds(5);

    private readonly SynchronizationContext _context =
        SynchronizationContext.Current ?? throw new InvalidOperationException("Create it on the UI thread.");

    private readonly IDialogs _dialogs;
    private readonly Task _following;
    private ConflictDecision? _answerForAll;
    private TransferConflict? _answeredForAll;

    internal TransferList(IDialogs dialogs)
    {
        _dialogs = dialogs;
        Manager = new TransferManager(AskAsync);
        _following = FollowAsync();
    }

    /// <summary>A copy arrived, or stopped on the way: the destination may have changed.</summary>
    internal event Action<TransferProgress>? Ended;

    public ObservableCollection<TransferRow> Rows { get; } = [];

    public bool IsCollapsed
    {
        get;
        set => SetProperty(ref field, value);
    }

    public int ActiveCount => Rows.Count(row => !row.IsFinished);

    public bool HasFinished => Rows.Any(row => row.IsFinished);

    public string Summary
    {
        get
        {
            var failed = Rows.Count(row => row.IsFailed);
            var cancelled = Rows.Count(row => row.Progress.State == TransferState.Cancelled);
            return ActiveCount > 0 ? $"{ActiveCount} in progress" : failed > 0 ? $"{failed} failed"
                : cancelled > 0 ? $"{cancelled} cancelled" : "All done";
        }
    }

    internal TransferManager Manager { get; }

    public void Cancel(TransferRow row)
    {
        ArgumentNullException.ThrowIfNull(row);
        Manager.Cancel(row.Progress.Id);
    }

    public void CancelAll() => Manager.CancelAll();

    public void ClearFinished()
    {
        foreach (var row in Rows.Where(row => row.IsFinished).ToList())
        {
            Rows.Remove(row);
        }

        Manager.RemoveFinished();
        RaisePropertyChanged("");
    }

    public async ValueTask DisposeAsync()
    {
        await Manager.DisposeAsync();
        await _following;
    }

    /// <summary>Cancels what reads from or writes to these files, and waits for it for a moment.</summary>
    internal async Task StopAsync(IFileSystem files)
    {
        var transfers = Manager.Transfers
            .Where(transfer => !transfer.IsFinished && (transfer.Request.Source == files || transfer.Request.Destination == files)).ToList();
        transfers.ForEach(transfer => Manager.Cancel(transfer.Id));
        using var timeout = new CancellationTokenSource(StopTimeout);
        try
        {
            await Task.WhenAll(transfers.Select(transfer => Manager.WaitAsync(transfer.Id, timeout.Token)));
        }
        catch (OperationCanceledException)
        {
            // A server that does not answer; the connection goes anyway.
        }
    }

    private async Task FollowAsync()
    {
        await foreach (var progress in Manager.ReadUpdatesAsync())
        {
            var row = Rows.FirstOrDefault(row => row.Progress.Id == progress.Id);
            var wasActive = row is not { IsFinished: true };
            if (row is null)
            {
                Rows.Insert(0, new TransferRow(progress));
                IsCollapsed = false;
            }
            else
            {
                row.Update(progress);
            }

            if (row is null || progress.IsFinished)
            {
                RaisePropertyChanged("");
            }

            if (wasActive && progress.State is TransferState.Completed or TransferState.Cancelled or TransferState.Failed)
            {
                Ended?.Invoke(progress);
            }
        }
    }

    /// <summary>Called on a background thread, one conflict at a time.</summary>
    private Task<ConflictDecision> AskAsync(TransferConflict conflict, CancellationToken cancellationToken)
    {
        var result = new TaskCompletionSource<ConflictDecision>(TaskCreationOptions.RunContinuationsAsynchronously);
        _context.Post(_ => _ = AnswerAsync(conflict, result, cancellationToken), null);
        return result.Task;
    }

    /// <summary>
    /// An answer for all counts until nothing is left to copy. The manager would keep it for good, and overwrite files
    /// without a word much later. It never counts between a file and a folder, where overwriting deletes the folder, nor for
    /// a risk that the question did not tell.
    /// </summary>
    private async Task AnswerAsync(TransferConflict conflict, TaskCompletionSource<ConflictDecision> result, CancellationToken cancellationToken)
    {
        try
        {
            if (_answerForAll is { } answer && Covers(answer, conflict))
            {
                result.TrySetResult(answer with { ApplyToAll = false });
                return;
            }

            var question = ConflictQuestion.For(conflict);
            var decision = await _dialogs.AskConflictAsync(question, cancellationToken);
            if (decision.ApplyToAll && question.CanApplyToAll && decision.Resolution != ConflictResolution.Cancel)
            {
                (_answerForAll, _answeredForAll) = (decision, conflict);
                _ = ForgetAnswerAsync();
            }

            result.TrySetResult(decision with { ApplyToAll = false });
        }
        catch (OperationCanceledException)
        {
            result.TrySetCanceled(CancellationToken.None);
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            result.TrySetException(exception); // Else the transfer would wait for ever.
        }
    }

    private bool Covers(ConflictDecision answer, TransferConflict conflict) => ConflictQuestion.IsSameKind(conflict)
        && (answer.Resolution != ConflictResolution.Overwrite || _answeredForAll!.WarnsOfAll(conflict));

    private async Task ForgetAnswerAsync()
    {
        while (Manager.Transfers.FirstOrDefault(transfer => !transfer.IsFinished) is { } transfer)
        {
            await Manager.WaitAsync(transfer.Id);
        }

        _answerForAll = null;
    }
}
