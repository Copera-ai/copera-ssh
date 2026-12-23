using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>One accepted write.</summary>
internal sealed record WriteRecord(ObjectId VaultId, string ItemId, bool IsDelete);

// Items (docs/api.md).
internal sealed partial class FakeServer
{
    /// <summary>Small, so that a pull needs more than one page.</summary>
    private const int ChangesPageSize = 4;

    /// <summary>In the order the server took them. Rotations are not in it.</summary>
    internal List<WriteRecord> Writes { get; } = [];

    internal int VersionConflicts { get; private set; }

    /// <summary>The next writes fail with this.</summary>
    internal ApiException? WriteFailure { get; set; }

    /// <summary>Only those to this vault; <c>null</c> for all.</summary>
    internal ObjectId? FailingVault { get; set; }

    /// <summary>Called by a write once it is stored, before it is answered.</summary>
    internal Action? OnWrite { get; set; }

    /// <summary>Items after the cursor, without ever splitting a <c>seq</c>.</summary>
    internal ApiChanges GetChanges(Caller caller, ObjectId vaultId, long cursor, int? limit)
    {
        var vault = Active(vaultId, caller);
        var newer = vault.Items.Values.Where(item => item.Seq > cursor).OrderBy(item => item.Seq).ThenBy(item => item.Id, StringComparer.Ordinal).ToList();
        List<ApiItemEnvelope> page = [];
        foreach (var item in newer.TakeWhile(item => page.Count < (limit ?? ChangesPageSize) || item.Seq == page[^1].Seq))
        {
            page.Add(item);
        }

        return new ApiChanges(page, page.Count == 0 ? Math.Max(cursor, vault.ChangeSeq) : page[^1].Seq, page.Count < newer.Count);
    }

    internal ApiItemEnvelope PutItem(Caller caller, ObjectId vaultId, ItemId itemId, ApiPutItemRequest request)
    {
        var vault = Writable(vaultId, caller);
        CheckBlob(request.Blob);
        CheckKeyVersion(vault, request.KeyVersion);
        CheckRev(vault, itemId, request.BaseRev);
        return Store(vault, new ApiItemEnvelope(
            itemId.ToString(), vaultId, request.BaseRev + 1, vault.ChangeSeq + 1, request.KeyVersion, Deleted: false, Date, request.Blob));
    }

    internal ApiItemEnvelope DeleteItem(Caller caller, ObjectId vaultId, ItemId itemId, long baseRev)
    {
        var vault = Writable(vaultId, caller);
        CheckRev(vault, itemId, baseRev);
        var current = vault.Items.GetValueOrDefault(itemId.ToString())
            ?? new ApiItemEnvelope(itemId.ToString(), vaultId, 0, 0, vault.KeyVersion, Deleted: false, Date);
        return current.Deleted ? current : Store(vault, current with { Rev = baseRev + 1, Seq = vault.ChangeSeq + 1, Deleted = true, Blob = null });
    }

    /// <summary>All or nothing, under one <c>seq</c>.</summary>
    internal ApiBatchResponse Batch(Caller caller, ObjectId vaultId, ApiBatchRequest request)
    {
        var vault = Writable(vaultId, caller);
        if (request.Ops.Count is 0 or > 500 || request.Ops.DistinctBy(op => op.Id).Count() != request.Ops.Count
            || request.Ops.Any(op => op.Deleted != op.Blob is null))
        {
            throw Fail(400, ApiErrorCode.ValidationError);
        }

        CheckKeyVersion(vault, request.KeyVersion);
        CheckRevs(vault, request.Ops.Select(op => (op.Id.ToString(), op.BaseRev)));
        vault.ChangeSeq++;
        List<ApiItemEnvelope> items =
        [
            .. request.Ops.Select(op => new ApiItemEnvelope(
                op.Id.ToString(), vaultId, op.BaseRev + 1, vault.ChangeSeq, request.KeyVersion, op.Deleted, Date, op.Blob)),
        ];
        foreach (var item in items)
        {
            vault.Items[item.Id] = item;
        }

        EmitChange(vault);
        return new ApiBatchResponse(vault.ChangeSeq, items);
    }

    private static ApiException Conflict(long rev) => new(409, ApiErrorCode.VersionConflict) { Rev = rev };

    private static void CheckRevs(FakeVault vault, IEnumerable<(string Id, long BaseRev)> bases)
    {
        var stale = bases.Select(item => (item.Id, item.BaseRev, Rev: vault.Items.GetValueOrDefault(item.Id)?.Rev ?? 0))
            .Where(item => item.Rev != item.BaseRev).Select(item => new ApiRevConflict(item.Id, item.Rev)).ToList();
        if (stale.Count > 0)
        {
            throw new ApiException(409, ApiErrorCode.VersionConflict) { Conflicts = stale };
        }
    }

    /// <summary>93 to 65,565 bytes, padded to 64, format 1.</summary>
    private static void CheckBlob(string text)
    {
        if (Base64Url.Decode(text) is not { Length: >= 93 and <= 65_565 } blob || (blob.Length - 29) % 64 != 0 || blob[0] != 1)
        {
            throw Fail(400, ApiErrorCode.ValidationError);
        }
    }

    private static void CheckKeyVersion(FakeVault vault, long keyVersion)
    {
        if (keyVersion != vault.KeyVersion)
        {
            throw new ApiException(409, ApiErrorCode.KeyVersionMismatch) { KeyVersion = vault.KeyVersion };
        }
    }

    private FakeVault Writable(ObjectId vaultId, Caller caller)
    {
        var vault = Active(vaultId, caller);
        if (!vault.Member(caller.UserId)!.Role.CanWrite())
        {
            throw Fail(403, ApiErrorCode.ReadOnly);
        }

        return WriteFailure is null || (FailingVault ?? vaultId) != vaultId ? vault : throw WriteFailure;
    }

    private void CheckRev(FakeVault vault, ItemId itemId, long baseRev)
    {
        var rev = vault.Items.GetValueOrDefault(itemId.ToString())?.Rev ?? 0;
        if (rev != baseRev)
        {
            VersionConflicts++;
            throw Conflict(rev);
        }
    }

    private ApiItemEnvelope Store(FakeVault vault, ApiItemEnvelope item)
    {
        vault.ChangeSeq = item.Seq;
        vault.Items[item.Id] = item;
        Writes.Add(new WriteRecord(vault.Id, item.Id, item.Deleted));
        EmitChange(vault);
        OnWrite?.Invoke();
        return item;
    }
}
