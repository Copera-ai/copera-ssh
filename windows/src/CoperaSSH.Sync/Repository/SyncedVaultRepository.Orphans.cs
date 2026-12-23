using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

// What only a person decides: changes that are not sent by themselves (docs/E2E-vaults.md §9.3), and items that do not open (§8.4).
public sealed partial class SyncedVaultRepository
{
    /// <summary>Refused changes and those from before this user lost a vault, per vault.</summary>
    public Task<IReadOnlyList<OrphanedChanges>> GetOrphanedChangesAsync() => Run<IReadOnlyList<OrphanedChanges>>(() =>
        [.. _vaults.Values.OrderBy(vault => vault.Id).Select(FindOrphans).OfType<OrphanedChanges>()]);

    /// <summary>
    /// "Send to [vault]" and "Try again". A change whose item has another version by now is sent only when it is in
    /// <paramref name="replace"/>; else it goes on waiting. Of several changes of one item only the first goes, whatever was
    /// chosen: the person has not seen the others next to it. They wait, and show that the item changed.
    /// </summary>
    /// <param name="vaultId">The vault.</param>
    /// <param name="replace">The changes the person chose to put in the place of the current version.</param>
    /// <param name="only">Only the changes of these items; <c>null</c> for all.</param>
    public Task SendOrphanedChangesAsync(
        ObjectId vaultId, IReadOnlyCollection<OrphanId>? replace = null, IReadOnlyCollection<ItemId>? only = null) => ExclusiveAsync(_ =>
    {
        lock (_state)
        {
            var vault = Find(vaultId);
            RequireWritable(vault);
            if (FindOrphans(vault) is not { } orphans)
            {
                return Task.CompletedTask;
            }

            if (!orphans.CanSend)
            {
                throw new SyncException(SyncError.InvalidState, "not up to date");
            }

            var chosen = orphans.Changes.Where(change => !change.HasChangedSince || replace?.Contains(change.Id) == true)
                .Select(change => change.Id).ToHashSet();
            _cache.InTransaction(() =>
            {
                var outbox = _cache.GetOutbox(vaultId);
                var taken = outbox.Where(entry => entry.State != OutboxState.Pending).Select(entry => entry.ItemId).ToHashSet();
                foreach (var entry in outbox.Where(entry => chosen.Contains(IdOf(entry)) && only?.Contains(entry.ItemId) != false))
                {
                    _cache.UpdateOutbox(entry with { State = OutboxState.Pending, IsBehind = false, Base = null });
                }

                foreach (var kept in _cache.GetKept(vaultId).Where(kept => chosen.Contains(IdOf(kept)) && only?.Contains(kept.ItemId) != false))
                {
                    var document = ItemCodec.TryOpen(kept.Edited, kept.ItemId, vaultId, vault.Keys);
                    if (document is null && kept.Edited is not null)
                    {
                        continue; // Its key is not here: it stays.
                    }

                    // What is shown for an item that does not open is not what the server has.
                    var isSame = ItemCodec.SameFields(document, CurrentDocument(vault, kept.ItemId));
                    if (taken.Contains(kept.ItemId))
                    {
                        if (!isSame)
                        {
                            continue;
                        }
                    }
                    else if (!isSame || _cache.GetItem(vaultId, kept.ItemId) is { IsUnreadable: true })
                    {
                        taken.Add(kept.ItemId);
                        Enqueue(vault, new ItemWrite(kept.ItemId, document), replacesUnreadable: true);
                    }

                    _cache.DeleteKept(kept.RowId);
                }
            });
            ShowStored(vault);
        }

        RequestSync();
        return Task.CompletedTask;
    });

    /// <summary>
    /// "Copy to another vault": the items get new ids in <paramref name="destination"/>, without their references, and are then
    /// discarded with the deletes. What this app cannot copy, because it does not know the kind or has no key, goes on waiting.
    /// </summary>
    /// <param name="vaultId">The vault.</param>
    /// <param name="destination">Where the items go.</param>
    /// <param name="changes">Those the person saw. Any other goes on waiting.</param>
    public Task CopyOrphanedChangesAsync(ObjectId vaultId, ObjectId destination, IReadOnlyCollection<OrphanId> changes)
    {
        ArgumentNullException.ThrowIfNull(changes);
        return ExclusiveAsync(_ =>
        {
            lock (_state)
            {
                var target = Find(destination);
                if (_vaults.GetValueOrDefault(vaultId) is not { } vault || FindOrphans(vault) is not { } orphans)
                {
                    return Task.CompletedTask;
                }

                var done = orphans.Changes.Where(change => changes.Contains(change.Id))
                    .Where(change => change.IsDelete || change.Item is { } item && (item is not UnknownItem || VaultEdits.IsTagList(item)))
                    .ToList();
                var edited = done.Where(change => !change.IsDelete).Select(change => change.Item!).Where(item => item is not UnknownItem)
                    .Aggregate(target.Snapshot, (snapshot, item) => snapshot.Put(Detach(item, destination)));
                HashSet<VaultRuntime> changed = [];
                Commit([(target, edited)], also: () => changed = DeleteOrphans(vaultId, done.Select(change => change.Id)));
                ShowStored(changed);
                AfterDiscard(vault);
            }

            return Task.CompletedTask;
        });
    }

    /// <summary>"Discard".</summary>
    /// <param name="vaultId">The vault.</param>
    /// <param name="changes">Those the person saw. Any other goes on waiting.</param>
    public Task DiscardOrphanedChangesAsync(ObjectId vaultId, IReadOnlyCollection<OrphanId> changes)
    {
        ArgumentNullException.ThrowIfNull(changes);
        return ExclusiveAsync(_ =>
        {
            lock (_state)
            {
                if (_vaults.GetValueOrDefault(vaultId) is { } vault && FindOrphans(vault) is { } orphans)
                {
                    HashSet<VaultRuntime> changed = [];
                    _cache.InTransaction(() => changed = DeleteOrphans(
                        vaultId, orphans.Changes.Select(change => change.Id).Where(changes.Contains)));
                    ShowStored(changed);
                    AfterDiscard(vault);
                }
            }

            return Task.CompletedTask;
        });
    }

    /// <summary>The items of a vault that do not open on this PC. One with a change of this user waiting is not listed.</summary>
    public Task<IReadOnlyList<UnreadableItem>> GetUnreadableItemsAsync(ObjectId vaultId) => Run<IReadOnlyList<UnreadableItem>>(() =>
    {
        var vault = Find(vaultId);
        return
        [
            .. FindUnreadable(vault).Select(item => new UnreadableItem(
                item.Id, Decode(ItemCodec.TryOpen(item.LastReadable, item.Id, vaultId, vault.Keys), item.Id, vaultId))),
        ];
    });

    /// <summary>
    /// "Restore the last readable version", after a confirmation: an edit like any other. Items that never opened stay as they
    /// are.
    /// </summary>
    public Task RestoreUnreadableItemsAsync(ObjectId vaultId, IReadOnlyCollection<ItemId> ids) => ReplaceUnreadableAsync(
        vaultId, ids, (vault, item) => ItemCodec.TryOpen(item.LastReadable, item.Id, vaultId, vault.Keys) is { } document
            ? new ItemWrite(item.Id, document)
            : null);

    /// <summary>"Delete", after a confirmation: for everyone in the vault.</summary>
    public Task DeleteUnreadableItemsAsync(ObjectId vaultId, IReadOnlyCollection<ItemId> ids) =>
        ReplaceUnreadableAsync(vaultId, ids, (_, item) => new ItemWrite(item.Id, null));

    private Task<bool> ReplaceUnreadableAsync(
        ObjectId vaultId, IReadOnlyCollection<ItemId> ids, Func<VaultRuntime, ItemRecord, ItemWrite?> replacement)
    {
        ArgumentNullException.ThrowIfNull(ids);
        return Run(() =>
        {
            var vault = Find(vaultId);
            RequireWritable(vault);
            _cache.InTransaction(() =>
            {
                foreach (var item in FindUnreadable(vault).Where(item => ids.Contains(item.Id)))
                {
                    if (replacement(vault, item) is { } write)
                    {
                        Enqueue(vault, write, replacesUnreadable: true);
                    }
                }
            });
            ShowStored(vault);
            RequestSync();
            return true;
        });
    }

    private IReadOnlyList<ItemRecord> FindUnreadable(VaultRuntime vault) =>
        vault.OldestVisibleKeyVersion is null ? [] : _cache.GetUnreadableItems(vault.Id);

    private OrphanedChanges? FindOrphans(VaultRuntime vault)
    {
        // A pending member has no access either; what waits goes out by itself once they have it again.
        var isPending = !vault.IsRemoved && vault.Info.Me.State == ApiMemberState.Pending;
        List<OrphanedChange> changes =
        [
            .. _cache.GetKept(vault.Id).Select(kept => Describe(
                vault, IdOf(kept), kept.ItemId, kept.Edited, kept.Base,
                vault.IsRemoved || isPending ? OrphanReason.LostAccess : OrphanReason.EarlierAccess,
                () => HasChanged(vault, kept))),
            .. _cache.GetOutbox(vault.Id).Where(entry => isPending || entry.State != OutboxState.Pending).Select(entry => Describe(
                vault, IdOf(entry), entry.ItemId, entry.Blob is null ? null : new SealedVersion(entry.KeyVersion, entry.Blob),
                _cache.GetItem(vault.Id, entry.ItemId)?.Readable, isPending ? OrphanReason.LostAccess : ReasonOf(entry.State),
                () => entry.IsBehind || entry.State == OutboxState.Unreadable
                    || _cache.GetItem(vault.Id, entry.ItemId) is { IsUnreadable: true })),
        ];
        return changes.Count == 0 ? null : new OrphanedChanges(
            vault.Snapshot.Vault, changes, LostAccess: vault.IsRemoved || isPending,
            CanSend: !vault.IsReadOnly && vault.HasCurrentKey && vault.Cursor >= vault.Info.ChangeSeq);
    }

    private static OrphanedChange Describe(
        VaultRuntime vault, OrphanId id, ItemId itemId, SealedVersion? edited, SealedVersion? source, OrphanReason reason, Func<bool> hasChanged) =>
        new(id, reason, Decode(ItemCodec.TryOpen(edited ?? source, itemId, vault.Id, vault.Keys), itemId, vault.Id), edited is null, hasChanged());

    /// <summary>
    /// By content: a rotation gives every item a new revision without changing it. A version that does not open, on either
    /// side, counts as changed.
    /// </summary>
    private bool HasChanged(VaultRuntime vault, KeptRecord kept)
    {
        var server = _cache.GetItem(vault.Id, kept.ItemId);
        if (server is { IsUnreadable: true })
        {
            return true;
        }

        if (kept is { Base: null, Edited: not null } && server is { IsDeleted: true })
        {
            return true; // Sending the change would bring back an item deleted since.
        }

        var source = ItemCodec.TryOpen(kept.Base, kept.ItemId, vault.Id, vault.Keys);
        return (source is null && kept.Base is not null) || !ItemCodec.SameFields(source, CurrentDocument(vault, kept.ItemId));
    }

    /// <summary>What the vault shows for an item: this user's change, or what the server has.</summary>
    private JsonObject? CurrentDocument(VaultRuntime vault, ItemId itemId) => _cache.GetOutboxEntry(vault.Id, itemId) is { } entry
        ? ItemCodec.TryOpen(entry.Blob, itemId, vault.Id, vault.Keys, entry.KeyVersion)
        : ItemCodec.TryOpen(_cache.GetItem(vault.Id, itemId)?.Readable, itemId, vault.Id, vault.Keys);

    /// <summary>
    /// Within the caller's transaction. A removed vault goes with its last change. Returns the vaults that got items back,
    /// because a move into this one ended.
    /// </summary>
    private HashSet<VaultRuntime> DeleteOrphans(ObjectId vaultId, IEnumerable<OrphanId> ids)
    {
        HashSet<VaultRuntime> changed = [];
        var outbox = _cache.GetOutbox(vaultId).ToDictionary(entry => entry.RowId);
        foreach (var id in ids)
        {
            if (id.IsKept)
            {
                _cache.DeleteKept(id.RowId);
            }
            else if (outbox.GetValueOrDefault(id.RowId) is { } entry)
            {
                _cache.DeleteOutbox(entry.RowId);
                _cache.KeepMoved(vaultId, entry.ItemId);
                changed.UnionWith(StopMoves(_cache.GetMovesWaitingFor(vaultId, entry.ItemId)));
            }
        }

        if (_vaults[vaultId].IsRemoved && _cache.CountUnsent(vaultId) == 0)
        {
            _cache.DeleteVault(vaultId);
        }

        return changed;
    }

    /// <summary>The memory follows what <see cref="DeleteOrphans"/> stored.</summary>
    private void AfterDiscard(VaultRuntime vault)
    {
        if (vault.IsRemoved && _cache.CountUnsent(vault.Id) == 0)
        {
            _vaults.Remove(vault.Id);
            vault.Dispose();
            Raise(new SyncNotification.StatusChanged(vault.Id));
        }
        else
        {
            ShowStored(vault);
        }
    }

    private void ShowStored(VaultRuntime vault)
    {
        RebuildSnapshot(vault);
        RaiseChanged(vault.Id);
        Raise(new SyncNotification.StatusChanged(vault.Id));
    }

    private static OrphanId IdOf(KeptRecord kept) => new(isKept: true, kept.RowId);

    private static OrphanId IdOf(OutboxRecord entry) => new(isKept: false, entry.RowId);

    private static OrphanReason ReasonOf(OutboxState state) => state switch
    {
        OutboxState.ReadOnly => OrphanReason.ReadOnly,
        OutboxState.LimitExceeded => OrphanReason.LimitExceeded,
        OutboxState.TooLarge => OrphanReason.TooLarge,
        OutboxState.Unreadable => OrphanReason.Unreadable,
        _ => OrphanReason.Invalid,
    };

    private static VaultItem? Decode(JsonObject? document, ItemId itemId, ObjectId vaultId) =>
        document is null ? null : ItemDocument.Decode(document, itemId, vaultId);

    private static VaultItem Detach(VaultItem item, ObjectId destination)
    {
        var copy = item with { Id = ItemId.NewId(), VaultId = destination, Metadata = ItemMetadata.Now() };
        return copy is ConnectionItem connection
            ? connection with { ParentId = null, KeyId = null, Extras = connection.Extras.With("jumpHostIds", null) }
            : copy;
    }
}
