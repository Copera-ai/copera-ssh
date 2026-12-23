using System.Security.Cryptography;
using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

// Moves between vaults (docs/E2E.md §10): the source is deleted only once the server has the whole move at the destination.
public sealed partial class SyncedVaultRepository
{
    /// <summary>
    /// A move deletes the source once the server accepted every item at the destination. If it refuses one, the source stays:
    /// see <see cref="SyncNotification.MoveStopped"/>.
    /// </summary>
    public Task<IReadOnlyDictionary<ItemId, ItemId>> TransferAsync(TransferRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);
        return Run<IReadOnlyDictionary<ItemId, ItemId>>(() =>
        {
            var source = Find(request.Source);
            var destination = Find(request.Destination);
            if (VaultTransfer.Plan(request, source.Snapshot, destination.Snapshot) is not { } plan)
            {
                return new Dictionary<ItemId, ItemId>();
            }

            if (plan.Source is null)
            {
                Commit([(destination, plan.Target)]);
            }
            else
            {
                Commit([(destination, plan.Target), (source, plan.Source)], before: () => RecordMove(source, destination, plan));
            }

            return plan.IdMap;
        });
    }

    /// <summary>
    /// For items copied into the vault from outside the account ("Sign in to sync"): which of them the server does not have as
    /// they were saved. The originals may be deleted only once this is complete. Ask again at every
    /// <see cref="SyncNotification.StatusChanged"/> of the vault, and in a later run of the app.
    /// </summary>
    /// <exception cref="VaultRepositoryException">The user has no such vault, or lost it: none of the items arrived.</exception>
    public Task<ArrivalReport> GetArrivalAsync(ObjectId vaultId, IReadOnlyCollection<ItemId> ids)
    {
        ArgumentNullException.ThrowIfNull(ids);
        return Run(() =>
        {
            var vault = Find(vaultId);
            var outbox = _cache.GetOutbox(vaultId).ToDictionary(entry => entry.ItemId, entry => entry.State);
            var kept = _cache.GetKept(vaultId).Select(change => change.ItemId).ToHashSet();
            var known = _cache.GetItems(vaultId).Select(item => item.Id).ToHashSet();
            List<ItemId> waiting = [];
            List<ItemId> refused = [];
            List<ItemId> missing = [];
            Dictionary<ItemId, string> versions = [];
            foreach (var id in ids.Union(vault.Snapshot.Items.Values.Where(VaultEdits.IsTagList).Select(item => item.Id)))
            {
                if (ShownVersion(vault, id) is { } version)
                {
                    versions[id] = version;
                }

                var isQueued = outbox.TryGetValue(id, out var state);
                if (kept.Contains(id) || (isQueued && state != OutboxState.Pending))
                {
                    refused.Add(id);
                }
                else if (isQueued || (!known.Contains(id) && vault.Phase.Kind != VaultPhaseKind.Synced))
                {
                    waiting.Add(id); // Or not known yet: the vault was not pulled in this run.
                }
                else if (!known.Contains(id))
                {
                    missing.Add(id);
                }
            }

            return new ArrivalReport(waiting, refused, missing) { Versions = versions };
        });
    }

    /// <summary>
    /// Saves an item from outside the account, but not over anything the caller does not know: the item has to be at
    /// <paramref name="version"/>. When someone else wrote it before the server has this one, theirs stays and this one is
    /// dropped, never merged.
    /// </summary>
    /// <param name="item">With the vault it goes into.</param>
    /// <param name="version">Of <see cref="ArrivalReport.Versions"/>; <c>null</c>: it is not there.</param>
    /// <returns>Its new version; <c>null</c> when it is not at <paramref name="version"/>, and nothing was saved.</returns>
    public Task<string?> AddAsync(VaultItem item, string? version)
    {
        ArgumentNullException.ThrowIfNull(item);
        return Run(() =>
        {
            var vault = Find(item.VaultId);
            if (ShownVersion(vault, item.Id) != version)
            {
                return null;
            }

            vault.Snapshot.Validate(item);
            Commit([(vault, vault.Snapshot.Put(item))], guest: item.Id);
            return ShownVersion(vault, item.Id);
        });
    }

    /// <summary>
    /// Asks the server, not the cache: for a vault that is about to receive items from outside the account. Fails when any
    /// part of it cannot be read.
    /// </summary>
    public async Task<VaultStanding> GetStandingAsync(ObjectId vaultId, CancellationToken cancellationToken = default)
    {
        var info = await _api.GetVaultAsync(vaultId, cancellationToken);
        if (info.Id != vaultId || info.Kind != ApiVaultKind.Shared || info.OwnerId != UserId || info.Me.UserId != UserId
            || info.Me.Role != ApiRole.Owner)
        {
            return new VaultStanding(IsOwner: false, IsShared: true, IsUntouched: false);
        }

        var access = await _api.GetAccessAsync(vaultId, cancellationToken);
        var members = await _api.GetMembersAsync(vaultId, cancellationToken);
        var isAlone = info is { MemberCount: 1, PendingCount: 0 } && members.All(member => member.UserId == UserId)
            && access.All(entry => entry.PrincipalType == ApiPrincipalType.User && entry.PrincipalId == UserId);
        return new VaultStanding(IsOwner: true, IsShared: !isAlone, IsUntouched: info.ChangeSeq == 0);
    }

    /// <summary>Taken from the sealed item: the change that waits, or what the server has.</summary>
    private string? ShownVersion(VaultRuntime vault, ItemId id)
    {
        var blob = _cache.GetOutboxEntry(vault.Id, id) is { } waiting ? waiting.Blob : _cache.GetItem(vault.Id, id)?.Blob;
        return blob is null ? null : Convert.ToBase64String(SHA256.HashData(blob));
    }

    private void RecordMove(VaultRuntime source, VaultRuntime destination, TransferResult plan)
    {
        var id = _cache.NextMoveId();
        foreach (var (from, to) in plan.IdMap)
        {
            var isRemoved = !plan.Source!.Items.ContainsKey(from);
            var waiting = isRemoved ? _cache.GetOutboxEntry(source.Id, from) : null;
            var edit = waiting?.Blob is null ? null : new SealedVersion(waiting.KeyVersion, waiting.Blob);
            var made = edit is null ? null : waiting!.IsBehind ? waiting.Base : _cache.GetItem(source.Id, from)?.Readable;
            _cache.AddMove(new MoveRecord(id, source.Id, from, destination.Id, to, isRemoved, edit, made));
        }
    }

    /// <summary>
    /// The destination does not take an item: the whole move ends, and what it was going to delete is back as it was. Within the
    /// caller's transaction; it then calls <see cref="ShowStored"/> on the vaults returned.
    /// </summary>
    private HashSet<VaultRuntime> StopMoves(IReadOnlyList<long> ids)
    {
        HashSet<VaultRuntime> changed = [];
        foreach (var move in _cache.TakeMoves(ids).Where(move => move.IsRemoved))
        {
            if (_vaults.GetValueOrDefault(move.VaultId) is not { IsRemoved: false } vault)
            {
                continue;
            }

            if (_cache.GetOutboxEntry(vault.Id, move.ItemId) is { Blob: null } delete)
            {
                _cache.DeleteOutbox(delete.RowId);
            }

            if (move.Edit is { } edit)
            {
                var server = _cache.GetItem(vault.Id, move.ItemId);
                _cache.Enqueue(vault.Id, move.ItemId, server?.Rev ?? 0, edit.KeyVersion, edit.Blob);
                MergeAgain(vault, _cache.GetOutboxEntry(vault.Id, move.ItemId)! with { IsBehind = true, Base = move.Base }, server);
            }

            if (changed.Add(vault))
            {
                Raise(new SyncNotification.MoveStopped(vault.Id, move.DestinationVaultId));
            }
        }

        return changed;
    }

    private void ShowStored(IEnumerable<VaultRuntime> vaults)
    {
        foreach (var vault in vaults)
        {
            ShowStored(vault);
        }
    }
}
