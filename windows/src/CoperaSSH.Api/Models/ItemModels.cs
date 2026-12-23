using System.Text.Json.Serialization;
using CoperaSSH.Crypto;

namespace CoperaSSH.Api;

// docs/api.md, "Items and sync".

/// <param name="Id">A string, not an <see cref="ItemId"/>: another member wrote it, and a bad one must not hide the rest.</param>
/// <param name="VaultId">The vault.</param>
/// <param name="Rev">Version of this item; 0 never exists.</param>
/// <param name="Seq">The vault's <c>changeSeq</c> when it was written.</param>
/// <param name="KeyVersion">Vault key it is sealed under.</param>
/// <param name="Deleted">A tombstone.</param>
/// <param name="UpdatedAt">RFC 3339.</param>
/// <param name="Blob">The sealed item; <c>null</c> for a tombstone.</param>
public sealed record ApiItemEnvelope(
    string Id, ObjectId VaultId, long Rev, long Seq, long KeyVersion, bool Deleted, string UpdatedAt, string? Blob = null);

/// <summary><c>GET /vaults/:id/changes</c>.</summary>
/// <param name="Cursor">Pass it back: every seq up to it was delivered in full.</param>
public sealed record ApiChanges(IReadOnlyList<ApiItemEnvelope> Items, long Cursor, bool HasMore);

/// <summary><c>PUT /vaults/:id/items/:itemId</c>. <paramref name="BaseRev"/> 0 creates.</summary>
public sealed record ApiPutItemRequest(long BaseRev, long KeyVersion, string Blob);

/// <summary>One operation of a batch. The server wants <c>blob: null</c> written out for a delete.</summary>
public sealed record ApiBatchOp(
    ItemId Id, long BaseRev, [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] string? Blob, bool Deleted);

/// <summary><c>POST /vaults/:id/items/batch</c>: all or nothing.</summary>
public sealed record ApiBatchRequest(long KeyVersion, IReadOnlyList<ApiBatchOp> Ops);

public sealed record ApiBatchResponse(long ChangeSeq, IReadOnlyList<ApiItemEnvelope> Items);
