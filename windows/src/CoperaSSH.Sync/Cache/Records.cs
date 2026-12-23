using System.Text.Json.Serialization;
using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>Why an outbox entry waits.</summary>
internal enum OutboxState
{
    Pending,

    // Everything below is kept and shown, and only a person sends it again (docs/E2E-vaults.md §9.3).

    /// <summary>The user may only view the vault.</summary>
    ReadOnly,

    LimitExceeded,

    Invalid,

    TooLarge,

    /// <summary>It would replace a version this app cannot read, which only a person may decide (§8.4).</summary>
    Unreadable,
}

/// <summary>A sealed item and the key that opens it.</summary>
internal sealed record SealedVersion(long KeyVersion, byte[] Blob);

/// <summary>A vault as the server described it. Its grant and pins are sealed; names are metadata the server sees (§1).</summary>
/// <param name="Info">The server's record.</param>
/// <param name="Cursor">Everything up to here was pulled.</param>
/// <param name="LocalMaxKeyVersion">Kept apart from the rest: it belongs to the vault id and outlives a removal (§6.4).</param>
/// <param name="Removed">Only its kept changes are left.</param>
/// <param name="Position">In the server's list.</param>
internal sealed record VaultRecord(ApiVault Info, long Cursor, long LocalMaxKeyVersion, bool Removed, int Position);

/// <summary>This user's sealed pin about a member. It opens only under the label of its kind.</summary>
internal sealed record PinRecord(PinKind Kind, byte[] Pin);

/// <summary>A grant this device opened. <paramref name="Pin"/> is the granter's pin it opened with; <c>null</c> for a self-grant.</summary>
internal sealed record GrantRecord(ApiVaultGrant Grant, PinRecord? Pin);

/// <summary>An item as the server has it; <paramref name="Blob"/> is <c>null</c> for a tombstone.</summary>
internal sealed record ItemRecord(ItemId Id, long Rev, long Seq, long KeyVersion, byte[]? Blob)
{
    internal bool IsDeleted => Blob is null;

    /// <summary>The blob does not open, or is not an item (§8.4): kept as it came.</summary>
    internal bool IsUnreadable { get; init; }

    /// <summary>For an unreadable item: the version before it that opened.</summary>
    internal SealedVersion? LastReadable { get; init; }

    /// <summary>What can be shown of it, and what later versions are compared with.</summary>
    internal SealedVersion? Readable => IsUnreadable ? LastReadable : Blob is null ? null : new SealedVersion(KeyVersion, Blob);
}

/// <summary>A sealed local write the server has not accepted; <paramref name="Blob"/> is <c>null</c> for a delete.</summary>
/// <param name="RowId">Creation order.</param>
/// <param name="VaultId">The vault.</param>
/// <param name="ItemId">The item: at most one entry each.</param>
/// <param name="BaseRev">The server version it builds on; 0 creates.</param>
/// <param name="KeyVersion">The key it is sealed under.</param>
/// <param name="Blob">The sealed item.</param>
/// <param name="Edits">Grows on every edit, so a push that raced one keeps the newer content.</param>
/// <param name="State">Why it waits.</param>
internal sealed record OutboxRecord(
    long RowId, ObjectId VaultId, ItemId ItemId, long BaseRev, long KeyVersion, byte[]? Blob, long Edits, OutboxState State)
{
    /// <summary>
    /// The content is not merged with the version of <see cref="BaseRev"/>, because it did not fit or a key is missing. It is
    /// not sent like that: it would undo what others wrote.
    /// </summary>
    internal bool IsBehind { get; init; }

    /// <summary>When it is behind, the version the content was made on; <c>null</c> when there was none.</summary>
    internal SealedVersion? Base { get; init; }

    /// <summary>
    /// It came from outside the account (<see cref="SyncedVaultRepository.AddAsync"/>): when someone else writes the item before
    /// the server has this version, theirs stays and this one goes, without merging. The next edit in the app ends that.
    /// </summary>
    internal bool Yields { get; init; }
}

/// <summary>One item of a move that the server does not have whole at its destination yet (docs/E2E.md §10).</summary>
/// <param name="Id">Of the move: the same for all its items.</param>
/// <param name="VaultId">Where the item was.</param>
/// <param name="ItemId">Its id there.</param>
/// <param name="DestinationVaultId">Where it goes.</param>
/// <param name="DestinationItemId">Its id there.</param>
/// <param name="IsRemoved">To be deleted at the source; false for a key that was only copied along.</param>
/// <param name="Edit">A change of the item that had not been sent: it comes back if the move stops.</param>
/// <param name="Base">The version <paramref name="Edit"/> was made on.</param>
internal sealed record MoveRecord(
    long Id, ObjectId VaultId, ItemId ItemId, ObjectId DestinationVaultId, ItemId DestinationItemId, bool IsRemoved, SealedVersion? Edit,
    SealedVersion? Base);

/// <summary>A change from before this user lost the vault (§9.3). It outlives the vault coming back, and waits for a person.</summary>
/// <param name="RowId">Creation order.</param>
/// <param name="ItemId">The item. Two memberships may have left a change each.</param>
/// <param name="Edited">The change; <c>null</c> deletes.</param>
/// <param name="Base">The server version it was made on; <c>null</c> when there was none.</param>
internal sealed record KeptRecord(long RowId, ItemId ItemId, SealedVersion? Edited, SealedVersion? Base);

/// <summary>A new recovery key whose upload is not settled, or how it ended (docs/E2E.md §5.4). Wraps only, never the key.</summary>
internal sealed record RecoveryChange(string Sent, string Previous, RecoveryKeyNotice Notice);

/// <summary>What an offline start needs: the member as last seen online, and the account's public and sealed keys.</summary>
internal sealed record AccountMeta(ApiSession Session, ApiKeyBundle Bundle);

[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, RespectNullableAnnotations = true, RespectRequiredConstructorParameters = true)]
[JsonSerializable(typeof(AccountMeta))]
[JsonSerializable(typeof(RecoveryChange))]
internal sealed partial class CacheJsonContext : JsonSerializerContext;
