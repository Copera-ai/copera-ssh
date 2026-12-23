using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

public enum SyncError
{
    NotSignedIn,

    /// <summary>The operation needs an unlocked account: the keys on this PC.</summary>
    Locked,

    /// <summary>A value from the server does not decode.</summary>
    MalformedServerData,

    /// <summary>docs/E2E.md §4.5: the unwrapped keys belong to another account. Nothing was stored.</summary>
    KeysDoNotMatchAccount,

    /// <summary>Length, character or checksum.</summary>
    RecoveryKeyTypo,

    /// <summary>Well formed, but it does not open the account.</summary>
    WrongRecoveryKey,

    RecoveryConfirmationMismatch,

    /// <summary>Signing out would lose <see cref="SyncException.Count"/> changes: warn, then call it with <c>force</c>.</summary>
    UnsyncedChanges,

    /// <summary>The state of the vault's key forbids writes. A viewer gets the repository's own <c>ReadOnly</c>.</summary>
    ReadOnly,

    /// <summary>The vault was re-keyed and this PC's new grant has not arrived: the last accepted items, read-only.</summary>
    WaitingForKey,

    VaultKeyUnavailable,

    /// <summary>Only the vault's owner or a manager may do it.</summary>
    NotManager,

    /// <summary>The published key of <see cref="SyncException.UserId"/> is not the pinned one.</summary>
    SecurityKeyChanged,

    /// <summary>The verification moved after the code was computed: start over.</summary>
    VerificationRoundChanged,

    /// <summary>The server calls a verification complete that this user never confirmed.</summary>
    VerificationNotCompared,

    /// <summary>A revealed nonce does not open its commitment: someone may be intercepting.</summary>
    CommitmentMismatch,

    PairingDenied,
    PairingExpired,

    /// <summary>
    /// The server knows this PC as approved, but the key it was approved with cannot be used any more, such as after the TPM
    /// was cleared. No other device can approve it again: offer the recovery key, and signing out.
    /// </summary>
    DeviceKeyLost,
    RotationFailed,

    /// <summary>The recovery key was changed on another device at the same time: the new one was not made.</summary>
    RecoveryKeyChangedElsewhere,

    /// <summary>The item does not fit in a sealed envelope (65,532 bytes of JSON).</summary>
    ItemTooLarge,

    /// <summary>The cache file cannot be read. Signing out deletes it.</summary>
    CacheUnreadable,

    /// <summary>
    /// The cache is of an older version of the app, with <see cref="SyncException.Count"/> changes that were never sent. It is
    /// left as it is; signing out with <c>force</c> deletes it.
    /// </summary>
    CacheOutdated,

    /// <summary>The operation does not fit the current state.</summary>
    InvalidState,
}

/// <summary>A failure of the account or the sync engine. The message is a sentence for the user, without keys or plaintext.</summary>
public sealed class SyncException(SyncError error, string? detail = null, Exception? innerException = null) : Exception(null, innerException)
{
    public SyncError Error { get; } = error;

    /// <summary>For logs.</summary>
    public string? Detail { get; } = detail;

    public int Count { get; init; }

    public ObjectId? UserId { get; init; }

    public override string Message => MessageFor(Error, Count);

    internal static string MessageFor(SyncError error, int count = 0) => error switch
    {
        SyncError.NotSignedIn => "You are signed out. Sign in again.",
        SyncError.Locked => "Your vaults are locked on this PC. Sign in again to unlock them.",
        SyncError.MalformedServerData => "The server sent data this app cannot read.",
        SyncError.KeysDoNotMatchAccount => "These keys do not belong to this account. Nothing was saved.",
        SyncError.RecoveryKeyTypo => "That recovery key has a typo. Check it and try again.",
        SyncError.WrongRecoveryKey => "That recovery key does not open this account.",
        SyncError.RecoveryConfirmationMismatch => "The groups you typed do not match your recovery key.",
        SyncError.UnsyncedChanges when count == 1 => "1 change has not synced yet and will be lost.",
        SyncError.UnsyncedChanges => $"{count} changes have not synced yet and will be lost.",
        SyncError.ReadOnly => "You can only view this vault.",
        SyncError.WaitingForKey => "This vault was re-keyed. Changes are paused until this PC receives the new key.",
        SyncError.VaultKeyUnavailable => "This vault's key is not available on this PC yet.",
        SyncError.NotManager => "Only the vault's owner or a manager can do that.",
        SyncError.SecurityKeyChanged => "This person's security key changed. Verify them again before sharing.",
        SyncError.VerificationRoundChanged => "The verification changed after you compared the code. Start over.",
        SyncError.VerificationNotCompared => "The server says it is complete, but you have not compared the code. Start over.",
        SyncError.CommitmentMismatch => "The verification failed, so someone may be intercepting it. Start over.",
        SyncError.PairingDenied => "The request was denied.",
        SyncError.PairingExpired => "The request expired. Start again.",
        SyncError.DeviceKeyLost =>
            "This PC was approved before, but its security key can no longer be used. Enter your recovery key, or sign out and sign in "
            + "again to approve it as a new device.",
        SyncError.RotationFailed => "The vault's keys could not be rotated. It will be tried again on the next sync.",
        SyncError.RecoveryKeyChangedElsewhere => "Your recovery key was changed on another device. Use that one, or change it again.",
        SyncError.ItemTooLarge => "This item is too large to save.",
        SyncError.CacheOutdated =>
            "This PC has changes that never synced, saved by an older version of the app that this one cannot read. Signing out deletes them.",
        SyncError.CacheUnreadable => "The copy of your vaults on this PC could not be read.",
        _ => "That cannot be done right now.",
    };
}
