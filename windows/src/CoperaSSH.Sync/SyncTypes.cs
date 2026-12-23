using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

public enum VaultPhaseKind
{
    Syncing,
    Synced,

    /// <summary>No connection; edits are queued.</summary>
    Offline,

    /// <summary>"Waiting for new key": the last accepted items, read-only, until the grant arrives.</summary>
    WaitingForKey,

    /// <summary>"Waiting for access": this member is pending. Nothing to show.</summary>
    WaitingForAccess,

    /// <summary>The grant comes from <see cref="VaultPhase.UserId"/>, whose key is not the pinned one. It was not opened.</summary>
    GranterKeyChanged,

    /// <summary>"This vault's key was rolled back by the server": read-only.</summary>
    KeyRolledBack,

    /// <summary>This app is rotating the keys because someone lost access.</summary>
    Rotating,

    /// <summary><see cref="VaultPhase.Message"/> says what.</summary>
    Error,
}

/// <summary>What a vault is doing.</summary>
public sealed record VaultPhase(VaultPhaseKind Kind, ObjectId? UserId = null, string? Message = null)
{
    public static VaultPhase Syncing { get; } = new(VaultPhaseKind.Syncing);

    public static VaultPhase Synced { get; } = new(VaultPhaseKind.Synced);

    public static VaultPhase Offline { get; } = new(VaultPhaseKind.Offline);

    public static VaultPhase WaitingForKey { get; } = new(VaultPhaseKind.WaitingForKey);

    public static VaultPhase WaitingForAccess { get; } = new(VaultPhaseKind.WaitingForAccess);

    public static VaultPhase KeyRolledBack { get; } = new(VaultPhaseKind.KeyRolledBack);

    public static VaultPhase Rotating { get; } = new(VaultPhaseKind.Rotating);

    public static VaultPhase GranterKeyChanged(ObjectId userId) => new(VaultPhaseKind.GranterKeyChanged, UserId: userId);

    public static VaultPhase Error(string message) => new(VaultPhaseKind.Error, Message: message);

    /// <summary>The key is missing or not to be trusted: no pull, no writes.</summary>
    internal bool IsBlocked => Kind is VaultPhaseKind.WaitingForAccess or VaultPhaseKind.GranterKeyChanged or VaultPhaseKind.KeyRolledBack;
}

/// <summary>The sync state of one vault, for the vault switcher and the status bar.</summary>
/// <param name="Phase">What it is doing. A vault may be <see cref="VaultPhase.Synced"/> and still hold refused changes.</param>
/// <param name="PendingChanges">Local changes the server does not have, <see cref="RefusedChanges"/> included.</param>
/// <param name="IsReadOnly">A viewer, or a key state that forbids writes.</param>
/// <param name="LastSyncedAt">In this run of the app.</param>
public sealed record VaultSyncStatus(VaultPhase Phase, int PendingChanges, bool IsReadOnly, DateTimeOffset? LastSyncedAt)
{
    /// <summary>
    /// Those that wait for a person: <see cref="SyncedVaultRepository.GetOrphanedChangesAsync"/>.
    /// </summary>
    public int RefusedChanges { get; init; }

    /// <summary>"N items in [vault] can't be read": <see cref="SyncedVaultRepository.GetUnreadableItemsAsync"/>.</summary>
    public int UnreadableItems { get; init; }

    /// <summary>The only state to show as "synced": nothing waits, and nothing was refused.</summary>
    public bool IsFullySynced => Phase.Kind == VaultPhaseKind.Synced && PendingChanges == 0;

    /// <summary>The items are the last ones accepted before a newer key: show them as stale.</summary>
    public bool ShowsStaleItems => Phase.Kind == VaultPhaseKind.WaitingForKey;
}

/// <summary>What the server does not have of the items copied into a vault, its list of tags included.</summary>
/// <param name="Waiting">On their way.</param>
/// <param name="Refused">They wait for a person: <see cref="SyncedVaultRepository.GetOrphanedChangesAsync"/>.</param>
/// <param name="Missing">Neither there nor on their way, as after signing out before they were sent: save them again.</param>
public sealed record ArrivalReport(IReadOnlyList<ItemId> Waiting, IReadOnlyList<ItemId> Refused, IReadOnlyList<ItemId> Missing)
{
    /// <summary>The server accepted every one, so the originals may go.</summary>
    public bool IsComplete => Waiting.Count + Refused.Count + Missing.Count == 0;

    /// <summary>
    /// What the account shows of an item now: another value after every change of it, and none for one that is not there. It
    /// tells nothing about what is in the item.
    /// </summary>
    public IReadOnlyDictionary<ItemId, string> Versions { get; init; } = new Dictionary<ItemId, string>();
}

/// <summary>Whose a shared vault is and who sees it, as the server says.</summary>
/// <param name="IsOwner">This user is the owner of this shared vault.</param>
/// <param name="IsShared">Someone else is a member, waits to be one, or a person or a team has access.</param>
/// <param name="IsUntouched">Nothing was ever written to it.</param>
public sealed record VaultStanding(bool IsOwner, bool IsShared, bool IsUntouched);

public enum MemberKeyStatus
{
    /// <summary>This user.</summary>
    Me,

    /// <summary>The security code was compared, and the key is still that one.</summary>
    Verified,

    /// <summary>Trusted on first use, or not needed yet: offer "Verify".</summary>
    Unverified,

    /// <summary>"[name]'s security key changed".</summary>
    KeyChanged,

    /// <summary>They have no keys yet.</summary>
    NotSetUp,
}

/// <summary>A member for the members screen. The server's record says why they are one (<see cref="ApiMember.Sources"/>).</summary>
public sealed record VaultMember(ApiMember Member, MemberKeyStatus KeyStatus)
{
    /// <summary>
    /// Their key is not the one this PC remembers: offer "Forget security key…"
    /// (<see cref="SyncedVaultRepository.ForgetSecurityKeyAsync"/>), never as part of another action.
    /// </summary>
    public bool CanForgetKey { get; init; }
}

/// <summary>Why a change waits for a person.</summary>
public enum OrphanReason
{
    /// <summary>"You no longer have access to [vault]".</summary>
    LostAccess,

    /// <summary>Made before this user lost the vault, which is back now.</summary>
    EarlierAccess,

    /// <summary>"You can only view [vault]".</summary>
    ReadOnly,

    /// <summary>The vault is full.</summary>
    LimitExceeded,

    /// <summary>The server does not accept it.</summary>
    Invalid,

    TooLarge,

    /// <summary>The current version of the item can't be read, and sending the change would replace it.</summary>
    Unreadable,
}

/// <summary>Names a change in the calls about it.</summary>
public readonly record struct OrphanId
{
    internal OrphanId(bool isKept, long rowId) => (IsKept, RowId) = (isKept, rowId);

    internal bool IsKept { get; }

    internal long RowId { get; }
}

/// <summary>One local change the server does not have and that is not sent by itself.</summary>
/// <param name="Id">For the calls about it.</param>
/// <param name="Reason">Why it waits.</param>
/// <param name="Item">
/// The item with the change, or the item to delete. <c>null</c> when it cannot be shown: its key is not here.
/// </param>
/// <param name="IsDelete">It deletes the item.</param>
/// <param name="HasChangedSince">
/// The vault has another version now than the one this change was made on: ask whether to replace it.
/// </param>
public sealed record OrphanedChange(OrphanId Id, OrphanReason Reason, VaultItem? Item, bool IsDelete, bool HasChangedSince);

/// <summary>
/// Local changes that wait for a person (docs/E2E-vaults.md §9.3): offer "Send to [vault]" ("Try again" for refused ones),
/// "Copy to another vault" and "Discard". Nothing drops them without that choice.
/// </summary>
/// <param name="Vault">Where they were made.</param>
/// <param name="Changes">In the order they were made.</param>
/// <param name="LostAccess">True when this user has no access to the vault now.</param>
/// <param name="CanSend">The user may write there, and the vault is up to date.</param>
public sealed record OrphanedChanges(Vault Vault, IReadOnlyList<OrphanedChange> Changes, bool LostAccess, bool CanSend)
{
    /// <summary>The edited items, without the deletes.</summary>
    public IEnumerable<VaultItem> Items => Changes.Where(change => !change.IsDelete).Select(change => change.Item).OfType<VaultItem>();
}

/// <summary>
/// An item of the vault that does not open on this PC (docs/E2E-vaults.md §8.4). Offer "Restore the last readable version",
/// when there is one, and "Delete", each with a confirmation.
/// </summary>
/// <param name="Id">The item.</param>
/// <param name="LastReadable">The version before it, which the vault goes on showing; <c>null</c> when none ever opened.</param>
public sealed record UnreadableItem(ItemId Id, VaultItem? LastReadable);

/// <summary>What the user has to know about a change of the recovery key whose answer was lost (docs/E2E.md §5.4).</summary>
public enum RecoveryKeyNotice
{
    None,

    /// <summary>Not settled yet. Say <see cref="RecoveryKeyChange.UnconfirmedMessage"/>.</summary>
    Unconfirmed,

    /// <summary>"Your new recovery key works, and the previous one no longer does." Without the new one: make another.</summary>
    NewKeyWorks,

    /// <summary>"Your recovery key was not changed. Keep using the previous one."</summary>
    PreviousKeyWorks,

    /// <summary>"Your recovery key was changed on another device." Neither of the two works.</summary>
    ChangedElsewhere,
}

/// <summary>A new recovery key.</summary>
/// <param name="RecoveryKey">13 groups of 4. Show it once, also when it is not confirmed; never log or store it.</param>
/// <param name="IsConfirmed">False when no answer came: show <see cref="UnconfirmedMessage"/> with the key.</param>
public sealed record RecoveryKeyChange(string RecoveryKey, bool IsConfirmed)
{
    public const string UnconfirmedMessage =
        "We could not confirm the change. Keep both your previous recovery key and this one until this app confirms which one works.";

    public override string ToString() => $"RecoveryKeyChange(redacted, confirmed: {IsConfirmed})";
}

/// <summary>Something the UI may react to, besides item changes. Raised on a background thread.</summary>
public abstract record SyncNotification
{
    private SyncNotification()
    {
    }

    /// <summary>A verification of this user moved.</summary>
    public sealed record Verification(ObjectId Id, ObjectId VaultId, ApiVerificationStatus Status, long Round) : SyncNotification;

    /// <summary>A device of this account asks for approval, or its request moved.</summary>
    public sealed record Pairing(ApiPairingRequest Request) : SyncNotification;

    /// <summary>A change of the recovery key was settled: read <see cref="SyncedVaultRepository.RecoveryKeyNotice"/>.</summary>
    public sealed record RecoveryKey(RecoveryKeyNotice Notice) : SyncNotification;

    /// <summary>Members or access of a vault changed.</summary>
    public sealed record Membership(ObjectId VaultId) : SyncNotification;

    public sealed record OwnerChanged(ObjectId VaultId, ObjectId? OwnerId) : SyncNotification;

    /// <summary>
    /// The destination of a move did not take an item. Say: "Some items could not be moved to [destination]. They are still in
    /// [source]." The refused ones are in <see cref="SyncedVaultRepository.GetOrphanedChangesAsync"/>; sending them again leaves
    /// a copy in both vaults.
    /// </summary>
    public sealed record MoveStopped(ObjectId SourceId, ObjectId DestinationId) : SyncNotification;

    /// <summary>Read <see cref="SyncedVaultRepository.GetStatus"/> again.</summary>
    public sealed record StatusChanged(ObjectId VaultId) : SyncNotification;
}
