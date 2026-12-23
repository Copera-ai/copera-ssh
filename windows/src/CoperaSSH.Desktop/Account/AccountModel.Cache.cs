using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

// The copy of the account's vaults on this PC, when it does not open.
public sealed partial class AccountModel
{
    private SyncException? _cacheProblem;

    /// <summary>
    /// Why it does not open. It may hold changes that never synced, so only the user deletes it: until then nobody can sign in
    /// here, and the file stays as it is.
    /// </summary>
    public SyncException? CacheProblem
    {
        get => _cacheProblem;
        private set => Set(ref _cacheProblem, value, nameof(CacheProblem));
    }

    /// <summary>"Try again", such as after a newer version of the app was installed.</summary>
    public Task RetryCacheAsync() => Mode == AccountMode.Account ? RestoreAsync() : SignInAsync();

    /// <summary>"Sign out": deletes that copy, always after a question.</summary>
    public async Task DeleteCacheAsync()
    {
        if (Session is null || CacheProblem is not { } problem)
        {
            return;
        }

        var request = new ConfirmRequest(
            problem.Count switch
            {
                0 => "Delete the copy on this PC?",
                1 => "1 change has not synced. Delete it?",
                var count => $"{count} changes have not synced. Delete them?",
            },
            "You are signed out, and changes made on this PC that never synced are lost. What is in your account stays there.",
            "Sign out and delete")
        { IsDestructive = true };
        if (await _dialogs.AskAsync(request) == DialogChoice.Primary)
        {
            await PerformAsync(() => LosingUnsentAsync(() => Session.SignOutAsync(force: true)));
            CacheProblem = null; // If the file is still there, the next sign-in says so.
        }
    }

    private static bool IsOfCache(SyncException exception) => exception.Error is SyncError.CacheOutdated or SyncError.CacheUnreadable;
}
