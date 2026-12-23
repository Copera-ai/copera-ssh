using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

// The vaults of this PC, and moving them into an account.
public sealed partial class AccountModel
{
    private MoveProblem? _moveProblem;
    private MoveJournal? _journal;
    private LocalVaultMove? _move;
    private MovePass? _nextPass;
    private Task _moving = Task.CompletedTask;

    /// <summary>What a pass over the vaults of this PC does. Of two that were asked for, the later one here goes.</summary>
    private enum MovePass
    {
        Advance,
        Retry,
        ContinueThere,
        UseNewVaults,
        MoveHere,
    }

    /// <summary>
    /// Why something is still on this PC only, after signing in. It stays there until <see cref="RetryMoveAsync"/>, or the
    /// next launch, moves it.
    /// </summary>
    public MoveProblem? MoveProblem
    {
        get => _moveProblem;
        private set => Set(ref _moveProblem, value, nameof(MoveProblem));
    }

    /// <summary>One for the life of the app: a pass that still runs and a sign-out write to the same.</summary>
    private MoveJournal Journal => _journal ??= new MoveJournal(_services.MoveJournalPath);

    /// <summary>The button of <see cref="MoveProblem"/> (<see cref="AccountText.MoveButton"/>), or its alternative.</summary>
    /// <param name="isThere">"Continue there" (<see cref="AccountText.MoveAlternative"/>).</param>
    public Task RetryMoveAsync(bool isThere = false) => PerformAsync(() => MoveLocalItemsAsync(MoveProblem?.Question switch
    {
        MoveQuestion.OfAnotherAccount or MoveQuestion.OfUnknownAccount => MovePass.MoveHere,
        MoveQuestion.VaultChanged => isThere ? MovePass.ContinueThere : MovePass.UseNewVaults,
        _ => MovePass.Retry,
    }));

    private async Task OpenLocalAsync()
    {
        try
        {
            _local ??= await Task.Run(_services.Local.Open);
            LocalProblem = null;
        }
        catch (LocalVaultException problem)
        {
            LocalProblem = problem;
            return;
        }

        _router.Use(_local);
        await StartStoreAsync();
        _isOpen = true;
        Refresh();
    }

    private void CloseLocal()
    {
        (_local as IDisposable)?.Dispose();
        _local = null;
    }

    /// <summary>Vaults that do not open cannot move; they stay as they are.</summary>
    private async Task NoteLocalItemsAsync()
    {
        var hasContent = false;
        try
        {
            _local ??= await Task.Run(_services.Local.Open);
            hasContent = await LocalItems.HasAnyAsync(_local);
        }
        catch (LocalVaultException)
        {
        }

        _settings.Update(settings => settings with { MovesLocalItems = hasContent });
    }

    /// <summary>
    /// Moves the vaults of this PC into the account. The originals go only once the server has every item as it is here; until
    /// then they stay, over failures, restarts and signing out. One pass at a time; returns when nothing asked for is left.
    /// </summary>
    private Task MoveLocalItemsAsync(MovePass pass)
    {
        _nextPass = _nextPass is { } next && next > pass ? next : pass;
        return _moving.IsCompleted ? _moving = RunMovePassesAsync() : _moving;
    }

    private async Task RunMovePassesAsync()
    {
        await Task.Yield();
        while (_nextPass is { } pass)
        {
            _nextPass = null;
            await MoveOnceAsync(pass);
        }
    }

    private async Task MoveOnceAsync(MovePass pass)
    {
        if (_repository is not { } account || User is not { } user || !MovesLocalItems)
        {
            return;
        }

        try
        {
            var local = _local ??= await Task.Run(_services.Local.Open);
            var isNew = _move is null;
            var move = _move ??= new LocalVaultMove(local, new AccountMoveDestination(account), user.UserId, Journal);
            if (isNew || pass != MovePass.Advance)
            {
                await account.SyncNowAsync(); // What the account has by now decides where the items go.
            }

            var outcome = await (pass switch
            {
                MovePass.Retry => move.RetryAsync(),
                MovePass.ContinueThere => move.ContinueThereAsync(),
                MovePass.UseNewVaults => move.UseNewVaultsAsync(),
                MovePass.MoveHere => move.MoveHereAsync(),
                _ => move.AdvanceAsync(),
            });
            if (pass != MovePass.Advance && outcome is MoveOutcome.Waiting)
            {
                await account.SyncNowAsync();
                outcome = await move.AdvanceAsync();
            }

            if (_repository != account)
            {
                return; // Signed out meanwhile.
            }

            MoveProblem = (outcome as MoveOutcome.Stopped)?.Problem;
            if (outcome is MoveOutcome.Finished finished)
            {
                await local.WipeAsync();
                Journal.Clear();
                Notice = AccountText.DescribeMoved(finished) ?? Notice;
            }

            if (outcome is MoveOutcome.Finished or MoveOutcome.Nothing)
            {
                _move = null;
                CloseLocal();
                _settings.Update(settings => settings with { MovesLocalItems = false });
                Refresh();
            }
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            if (_repository == account)
            {
                MoveProblem = new MoveProblem([], exception is VaultRepositoryException { Error: VaultRepositoryError.VaultNotFound }
                    ? "A vault of your account that takes them is gone."
                    : AccountText.Describe(exception));
            }
        }
    }

    /// <summary>
    /// For what deletes the account's copy on this PC. Noted before, so that a crash in between only copies again, and once more
    /// after it, for what a pass that was still running copied meanwhile.
    /// </summary>
    private async Task LosingUnsentAsync(Func<Task> work)
    {
        Journal.ForgetUnsent();
        try
        {
            await work();
        }
        finally
        {
            Journal.ForgetUnsent();
        }
    }

    /// <summary>The account is locked or gone. The vaults of this PC stay, and so does how far they got.</summary>
    private void PauseMove() => (_move, MoveProblem) = (null, null);
}
