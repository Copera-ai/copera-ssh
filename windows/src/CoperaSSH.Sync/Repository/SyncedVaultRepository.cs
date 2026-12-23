using System.Diagnostics;
using System.Threading.Channels;
using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>
/// The vaults of the account over the encrypted cache and the sync engine (docs/E2E.md §6–§10, docs/sync.md). An edit applies
/// at once, is sealed into the outbox and pushed later, so everything works offline.
/// </summary>
/// <remarks>
/// Two levels of exclusion. <c>_network</c> admits one round or sharing operation at a time, across its awaits.
/// <c>_state</c> guards the vaults in memory and each step of the cache, never across an await, so an edit does not wait for
/// the network. Events are raised in order on a background thread, outside both.
/// </remarks>
public sealed partial class SyncedVaultRepository : IVaultRepository, IAsyncDisposable
{
    private readonly AccountContext _context;
    private readonly ISyncApi _api;
    private readonly SyncCache _cache;
    private readonly TimeSpan _listenAgainAfter;
    private readonly Lock _state = new();
    private readonly Dictionary<ObjectId, VaultRuntime> _vaults = [];
    private readonly Channel<Action> _events = Channel.CreateUnbounded<Action>(new UnboundedChannelOptions { SingleReader = true });

    internal SyncedVaultRepository(AccountContext context, ISyncApi api, SyncCache cache, TimeSpan listenAgainAfter)
    {
        _listenAgainAfter = listenAgainAfter;
        _context = context;
        _api = api;
        _cache = cache;
        _ = RaiseEventsAsync(_events.Reader);
        LoadFromCache();
    }

    public event EventHandler<VaultChangedEventArgs>? Changed;

    public event EventHandler<SyncNotification>? Notified;

    internal ISyncApi Api => _api;

    /// <summary>In the server's order.</summary>
    public Task<IReadOnlyList<Vault>> GetVaultsAsync() => Run<IReadOnlyList<Vault>>(() =>
    [
        .. _vaults.Values.Where(vault => !vault.IsRemoved).OrderBy(vault => vault.Position).ThenBy(vault => vault.Id)
            .Select(vault => vault.Snapshot.Vault),
    ]);

    public Task<VaultSnapshot> GetSnapshotAsync(ObjectId vaultId) => Run(() => Find(vaultId).Snapshot);

    public Task SaveAsync(VaultItem item)
    {
        ArgumentNullException.ThrowIfNull(item);
        return Edit(item.VaultId, snapshot =>
        {
            snapshot.Validate(item);
            return snapshot.Put(item);
        });
    }

    public Task RemoveAsync(IReadOnlyList<ItemId> ids, ObjectId vaultId) => Edit(vaultId, snapshot => snapshot.Remove(ids));

    public Task AddTagAsync(string tag, ObjectId vaultId) => Edit(vaultId, snapshot => snapshot.AddTags([tag]));

    public Task RenameTagAsync(string tag, string newName, ObjectId vaultId) => Edit(vaultId, snapshot => snapshot.RenameTag(tag, newName));

    public Task DeleteTagAsync(string tag, ObjectId vaultId) => Edit(vaultId, snapshot => snapshot.DeleteTag(tag));

    /// <summary><c>null</c> for an unknown vault.</summary>
    public VaultSyncStatus? GetStatus(ObjectId vaultId)
    {
        lock (_state)
        {
            return !_stopped && _vaults.TryGetValue(vaultId, out var vault)
                ? new VaultSyncStatus(vault.Phase, _cache.CountUnsent(vaultId), vault.IsReadOnly, vault.LastSyncedAt)
                {
                    RefusedChanges = vault.Info.Me.State == ApiMemberState.Pending ? _cache.CountUnsent(vaultId) : _cache.CountRefused(vaultId),
                    UnreadableItems = FindUnreadable(vault).Count,
                }
                : null;
        }
    }

    /// <summary>The server's record: owner, member counts and this user's role and state. <c>null</c> for an unknown vault.</summary>
    public ApiVault? GetInfo(ObjectId vaultId)
    {
        lock (_state)
        {
            return _vaults.TryGetValue(vaultId, out var vault) && !vault.IsRemoved ? vault.Info : null;
        }
    }

    /// <summary>Off the UI thread: sealing and the cache are quick, but they may wait for a page being applied.</summary>
    private Task<T> Run<T>(Func<T> work) => Task.Run(() =>
    {
        lock (_state)
        {
            return work();
        }
    });

    private Task<bool> Edit(ObjectId vaultId, Func<VaultSnapshot, VaultSnapshot> edit) => Run(() =>
    {
        var vault = Find(vaultId);
        var edited = edit(vault.Snapshot);
        if (!ReferenceEquals(edited, vault.Snapshot))
        {
            Commit([(vault, edited)]);
        }

        return true;
    });

    private VaultRuntime Find(ObjectId vaultId) =>
        _vaults.TryGetValue(vaultId, out var vault) && !vault.IsRemoved
            ? vault
            : throw new VaultRepositoryException(VaultRepositoryError.VaultNotFound);

    /// <summary>Seals every changed item into the outbox, all or nothing, and only then shows the edit.</summary>
    /// <param name="edits">The edited vaults, in the order to push them.</param>
    /// <param name="before">Stored with them, or not at all, and before them.</param>
    /// <param name="also">The same, after them.</param>
    /// <param name="guest">The item that came from outside the account: <see cref="OutboxRecord.Yields"/>.</param>
    private void Commit(
        IReadOnlyList<(VaultRuntime Vault, VaultSnapshot Edited)> edits, Action? before = null, Action? also = null, ItemId? guest = null)
    {
        foreach (var (vault, _) in edits)
        {
            RequireWritable(vault);
        }

        List<(VaultRuntime Vault, VaultSnapshot Stored, bool IsMerged)> stored = [];
        _cache.InTransaction(() =>
        {
            before?.Invoke();
            foreach (var (vault, edited) in edits)
            {
                var (snapshot, writes) = VaultEdits.Changes(vault.Snapshot, edited);
                var isMerged = false;
                foreach (var write in writes)
                {
                    isMerged |= Enqueue(vault, write, yields: write.Id == guest);
                }

                stored.Add((vault, snapshot, isMerged));
            }

            also?.Invoke();
        });
        foreach (var (vault, snapshot, isMerged) in stored)
        {
            vault.Snapshot = snapshot;
            if (isMerged)
            {
                RebuildSnapshot(vault);
            }

            RaiseChanged(vault.Id);
            Raise(new SyncNotification.StatusChanged(vault.Id));
        }

        RequestSync();
    }

    private static void RequireWritable(VaultRuntime vault)
    {
        if (!vault.Info.Me.Role.CanWrite())
        {
            throw new VaultRepositoryException(VaultRepositoryError.ReadOnly);
        }

        if (vault.IsReadOnly)
        {
            throw new SyncException(vault.Phase.Kind == VaultPhaseKind.WaitingForKey ? SyncError.WaitingForKey : SyncError.ReadOnly);
        }
    }

    /// <param name="vault">The vault.</param>
    /// <param name="write">The item.</param>
    /// <param name="replacesUnreadable">
    /// A person chose to replace a version this app cannot read. Without that choice the change is kept and shown (§8.4).
    /// </param>
    /// <param name="yields"><see cref="OutboxRecord.Yields"/>.</param>
    /// <returns>True when what is stored may differ from what was written: the edit was merged with a newer version.</returns>
    private bool Enqueue(VaultRuntime vault, ItemWrite write, bool replacesUnreadable = false, bool yields = false)
    {
        var server = _cache.GetItem(vault.Id, write.Id);
        var waiting = _cache.GetOutboxEntry(vault.Id, write.Id);
        if (write.Document is null && server is null or { IsDeleted: true } && _cache.GetSent(vault.Id, write.Id).Count == 0)
        {
            // The server never saw it, so there is nothing to delete there.
            if (waiting is not null)
            {
                _cache.DeleteOutbox(waiting.RowId);
            }

            if (!_cache.IsMovedAway(vault.Id, write.Id))
            {
                _cache.ForgetMovedTo(vault.Id, write.Id);
            }

            return false;
        }

        if (write.Document is not null)
        {
            _cache.KeepMoved(vault.Id, write.Id);
        }

        var isHeld = write.Document is not null && server is { IsUnreadable: true } && !replacesUnreadable
            && waiting?.State != OutboxState.Pending;
        var key = vault.CurrentKey ?? throw new SyncException(SyncError.VaultKeyUnavailable);
        var blob = write.Document is null ? null : ItemCodec.Seal(write.Document, write.Id, vault.Id, key);
        var state = isHeld ? OutboxState.Unreadable : OutboxState.Pending;
        if (blob is not null && waiting is { IsBehind: true } && (server is not { IsUnreadable: true } || isHeld))
        {
            // The edit is on content that lacks what others wrote since.
            MergeAgain(
                vault,
                waiting with { KeyVersion = key.KeyVersion, Blob = blob, Edits = waiting.Edits + 1, State = state, Yields = yields },
                server);
            return true;
        }

        _cache.Enqueue(vault.Id, write.Id, server?.Rev ?? 0, key.KeyVersion, blob, state, yields);
        return false;
    }

    /// <summary>Works offline: opens the cached grants and items and replays the outbox on top.</summary>
    private void LoadFromCache()
    {
        lock (_state)
        {
            foreach (var record in _cache.GetVaults())
            {
                var vault = new VaultRuntime(record.Info, record.Position)
                {
                    Cursor = record.Cursor,
                    LocalMaxKeyVersion = record.LocalMaxKeyVersion,
                    IsRemoved = record.Removed,
                };
                _vaults[vault.Id] = vault;
                OpenCachedGrants(vault);
                RebuildSnapshot(vault);
            }
        }
    }

    /// <summary>Only when a change of phase, key or access shows or hides items.</summary>
    private void RebuildIfNeeded(VaultRuntime vault)
    {
        if (vault.BuiltFor != vault.OldestVisibleKeyVersion)
        {
            RebuildSnapshot(vault);
            RaiseChanged(vault.Id);
        }
    }

    /// <summary>What the server has, then the outbox. Every item was checked when it was received (§8.4).</summary>
    private void RebuildSnapshot(VaultRuntime vault)
    {
        vault.BuiltFor = vault.OldestVisibleKeyVersion;
        Dictionary<ItemId, JsonObject> documents = [];
        if (vault.BuiltFor is { } oldest)
        {
            foreach (var item in _cache.GetItems(vault.Id).Where(item => item.KeyVersion >= oldest && item.KeyVersion <= vault.LocalMaxKeyVersion))
            {
                if (ItemCodec.TryOpen(item.Readable, item.Id, vault.Id, vault.Keys) is { } document)
                {
                    documents[item.Id] = document;
                }
            }

            foreach (var entry in _cache.GetOutbox(vault.Id))
            {
                if (entry.Blob is null)
                {
                    documents.Remove(entry.ItemId);
                }
                else if (ItemCodec.TryOpen(entry.Blob, entry.ItemId, vault.Id, vault.Keys, entry.KeyVersion) is { } document)
                {
                    documents[entry.ItemId] = document;
                }
            }
        }

        vault.Snapshot = VaultEdits.Build(vault.Info.ToModel(), documents, vault.Snapshot);
    }

    private void Persist(VaultRuntime vault) => _cache.SaveVault(RecordOf(vault));

    private static VaultRecord RecordOf(VaultRuntime vault) =>
        new(vault.Info, vault.Cursor, vault.LocalMaxKeyVersion, vault.IsRemoved, vault.Position);

    private void SetPhase(VaultRuntime vault, VaultPhase phase)
    {
        lock (_state)
        {
            if (vault.Phase == phase)
            {
                return;
            }

            vault.Phase = phase;
            if (phase.Kind == VaultPhaseKind.Synced)
            {
                vault.LastSyncedAt = DateTimeOffset.UtcNow;
            }

            RebuildIfNeeded(vault);
        }

        Raise(new SyncNotification.StatusChanged(vault.Id));
    }

    private void RaiseChanged(ObjectId? vaultId) =>
        _events.Writer.TryWrite(() => Changed?.Invoke(this, new VaultChangedEventArgs(vaultId)));

    private void Raise(SyncNotification notification) => _events.Writer.TryWrite(() => Notified?.Invoke(this, notification));

    private static async Task RaiseEventsAsync(ChannelReader<Action> events)
    {
        await foreach (var raise in events.ReadAllAsync())
        {
            try
            {
                raise();
            }
            catch (Exception exception)
            {
                // A handler that fails must not silence the ones that come after it.
                Trace.TraceError($"An event handler failed: {exception.GetType().Name}");
            }
        }
    }
}
