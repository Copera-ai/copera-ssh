namespace CoperaSSH.Sync;

/// <summary>Where the account is; the app shows one screen for each.</summary>
public enum AccountState
{
    /// <summary>
    /// "Sign in with Copera". The keys and the cache may still be here, because Copera ended the sign-in: the same member
    /// signs in again and goes on without pairing.
    /// </summary>
    SignedOut,

    /// <summary>
    /// Someone else signed in, and the member before them left changes the server does not have:
    /// <see cref="AccountSession.PendingSwitch"/>. Nothing of theirs was touched. Show its message with "Continue"
    /// (<see cref="AccountSession.ContinueSwitchAsync"/>) and "Cancel" (<see cref="AccountSession.CancelSwitchAsync"/>).
    /// </summary>
    NeedsSwitchConfirmation,

    /// <summary>The account's first device: <see cref="AccountSession.BeginSetupAsync"/>.</summary>
    NeedsKeySetup,

    /// <summary>
    /// The account has keys and this PC does not: <see cref="AccountSession.CreatePairingRequest"/> or
    /// <see cref="AccountSession.RecoverAsync"/>.
    /// </summary>
    NeedsDeviceApproval,

    /// <summary><see cref="AccountSession.Repository"/> is running.</summary>
    Ready,
}

/// <summary>What signing in as someone else would delete (docs/E2E.md §5.5).</summary>
/// <param name="Email">Whose changes they are; <c>null</c> when that is not known any more.</param>
/// <param name="WorkspaceName">Of their account: one person has another account in each workspace.</param>
/// <param name="UnsyncedChanges">Waiting, refused and kept ones.</param>
public sealed record AccountSwitch(string? Email, string? WorkspaceName, int UnsyncedChanges)
{
    /// <summary>For the user.</summary>
    public string Message
    {
        get
        {
            var account = Email is null ? "another account" : WorkspaceName is null ? Email : $"{Email} ({WorkspaceName})";
            return UnsyncedChanges == 1
                ? $"You have 1 unsynced change from {account}. It will be deleted if you continue."
                : $"You have {UnsyncedChanges} unsynced changes from {account}. They will be deleted if you continue.";
        }
    }

    public override string ToString() => $"AccountSwitch(redacted, changes: {UnsyncedChanges})";
}

/// <summary>The recovery key of a new account (docs/E2E.md §4.3).</summary>
/// <param name="RecoveryKey">13 groups of 4. Show it once; never log or store it.</param>
/// <param name="GroupsToConfirm">Indexes, from 0, of the groups the user types again before going on.</param>
public sealed record RecoveryKeyConfirmation(string RecoveryKey, IReadOnlyList<int> GroupsToConfirm)
{
    public override string ToString() => "RecoveryKeyConfirmation(redacted)";
}

/// <summary>How this PC presents itself and where it keeps the cache.</summary>
/// <param name="CacheDirectory"><c>null</c> keeps the cache in memory (tests).</param>
/// <param name="AppVersion">Shown in the list of devices.</param>
public sealed record AccountOptions(string? CacheDirectory, string? AppVersion = null)
{
    public string DeviceName { get; init; } = Environment.MachineName;

    /// <summary>How often a pairing asks the server for news.</summary>
    internal TimeSpan PollInterval { get; init; } = TimeSpan.FromSeconds(2);

    /// <summary>The wait before listening for changes again, after a failure that the API client did not handle.</summary>
    internal TimeSpan ListenAgainAfter { get; init; } = TimeSpan.FromSeconds(5);
}
