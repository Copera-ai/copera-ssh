using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

// To the server, and what happens to the changes it refuses (docs/E2E.md §9.3).
public sealed partial class SyncedVaultRepository
{
    private const int MaxPushConflicts = 3;

    /// <summary>
    /// Pushes the outbox in creation order. A conflict pulls, rebases and tries again; a refused entry is kept and shown,
    /// never dropped.
    /// </summary>
    private async Task PushOutboxAsync(CancellationToken cancellationToken)
    {
        long last = 0; // Entries up to this one are done for this round.
        long current = 0;
        var conflicts = 0;
        while (NextPending(last) is var (entry, vault))
        {
            (current, conflicts) = (entry.RowId, entry.RowId == current ? conflicts : 0);
            if (vault is null)
            {
                last = entry.RowId; // Its changes were set apart when it was closed.
                continue;
            }

            if (vault.IsReadOnly)
            {
                if (vault.Info.Me.Role == ApiRole.Viewer)
                {
                    Refuse(entry, OutboxState.ReadOnly);
                }

                last = entry.RowId;
                continue;
            }

            try
            {
                if (!await PushAsync(entry, vault, cancellationToken))
                {
                    last = entry.RowId;
                }
            }
            catch (ApiException exception)
            {
                switch (exception.Code)
                {
                    case ApiErrorCode.VersionConflict or ApiErrorCode.KeyVersionMismatch when ++conflicts <= MaxPushConflicts:
                        if (exception.Code == ApiErrorCode.KeyVersionMismatch)
                        {
                            await RefreshVaultAsync(vault, cancellationToken);
                        }

                        await PullAsync(vault, cancellationToken);
                        break;
                    case ApiErrorCode.VersionConflict or ApiErrorCode.KeyVersionMismatch:
                        last = entry.RowId;
                        break;
                    case ApiErrorCode.ReadOnly:
                        Refuse(entry, OutboxState.ReadOnly);
                        RequestSync(refresh: true); // The role changed.
                        break;
                    case ApiErrorCode.NotFound or ApiErrorCode.Forbidden or ApiErrorCode.PendingMember:
                        RequestSync(refresh: true);
                        last = entry.RowId;
                        break;
                    case ApiErrorCode.LimitExceeded:
                        Refuse(entry, OutboxState.LimitExceeded);
                        break;
                    case ApiErrorCode.ValidationError:
                        Refuse(entry, OutboxState.Invalid);
                        break;
                    case ApiErrorCode.PayloadTooLarge:
                        Refuse(entry, OutboxState.TooLarge);
                        break;
                    default:
                        throw;
                }
            }
        }
    }

    internal (OutboxRecord Entry, VaultRuntime? Vault)? NextPending(long after)
    {
        lock (_state)
        {
            return _cache.NextPending(after) is { } entry
                ? (entry, _vaults.GetValueOrDefault(entry.VaultId) is { IsRemoved: false } vault ? vault : null)
                : null;
        }
    }

    private void Refuse(OutboxRecord entry, OutboxState state)
    {
        lock (_state)
        {
            HashSet<VaultRuntime> changed = [];
            _cache.InTransaction(() =>
            {
                _cache.SetOutboxState(entry.RowId, entry.Edits, state);
                if (_cache.GetOutboxEntry(entry.VaultId, entry.ItemId)?.State == state)
                {
                    changed = StopMoves(_cache.GetMovesWaitingFor(entry.VaultId, entry.ItemId));
                }
            });
            ShowStored(changed);
        }

        Raise(new SyncNotification.StatusChanged(entry.VaultId));
    }

    /// <summary>False when the entry cannot be sealed under the current key: it stays.</summary>
    /// <param name="chosen">What <see cref="NextPending"/> gave. It is read again here: an edit may have replaced it since.</param>
    /// <param name="vault">Its vault.</param>
    /// <param name="cancellationToken">Stops waiting for the answer.</param>
    internal async Task<bool> PushAsync(OutboxRecord chosen, VaultRuntime vault, CancellationToken cancellationToken)
    {
        OutboxRecord entry;
        var isFirstTry = false;
        lock (_state)
        {
            if (_cache.GetOutboxEntry(vault.Id, chosen.ItemId) is not { State: OutboxState.Pending } latest)
            {
                return true; // Undone since.
            }

            if (latest.IsBehind)
            {
                MergeAgain(vault, latest, _cache.GetItem(vault.Id, latest.ItemId));
                ShowStored(vault);
                latest = _cache.GetOutboxEntry(vault.Id, latest.ItemId);
                if (latest is not { IsBehind: false, State: OutboxState.Pending })
                {
                    return latest is null;
                }
            }

            if (Reseal(latest, vault) is not { } resealed)
            {
                return false;
            }

            entry = resealed;
            if (entry.Blob is not null)
            {
                isFirstTry = _cache.AddSent(vault.Id, entry.ItemId, new SealedVersion(entry.KeyVersion, entry.Blob));
            }
        }

        ApiItemEnvelope envelope;
        try
        {
            envelope = entry.Blob is null
                ? await _api.DeleteItemAsync(vault.Id, entry.ItemId, entry.BaseRev, cancellationToken)
                : await _api.PutItemAsync(
                    vault.Id, entry.ItemId, new ApiPutItemRequest(entry.BaseRev, entry.KeyVersion, Base64Url.Encode(entry.Blob)),
                    cancellationToken);
        }
        catch (Exception exception) when (isFirstTry && LostAnswer.IsSettled(exception))
        {
            ForgetSent(entry, vault);
            throw;
        }

        lock (_state)
        {
            var hasReleased = false;
            _cache.InTransaction(() =>
            {
                _cache.DeleteSent(vault.Id, entry.ItemId);

                // What was sent, not the server's echo of it.
                _cache.SaveItem(vault.Id, new ItemRecord(entry.ItemId, envelope.Rev, envelope.Seq, entry.KeyVersion, entry.Blob));
                if (_cache.GetOutboxEntry(vault.Id, entry.ItemId) is { } latest)
                {
                    if (latest.Edits == entry.Edits)
                    {
                        _cache.DeleteOutbox(latest.RowId);
                    }
                    else
                    {
                        _cache.UpdateOutbox(latest with { BaseRev = envelope.Rev }); // Edited again during the push.
                    }
                }

                hasReleased = _cache.ReleaseMoves();
            });
            if (hasReleased)
            {
                RequestSync();
            }
        }

        Raise(new SyncNotification.StatusChanged(vault.Id));
        return true;
    }

    /// <summary>
    /// This version was surely not applied. A delete queued meanwhile, in case it had been, has nothing left to delete.
    /// </summary>
    private void ForgetSent(OutboxRecord entry, VaultRuntime vault)
    {
        lock (_state)
        {
            _cache.InTransaction(() =>
            {
                _cache.DeleteSent(vault.Id, entry.ItemId, entry.Blob);
                if (_cache.GetOutboxEntry(vault.Id, entry.ItemId) is { Blob: null })
                {
                    Enqueue(vault, new ItemWrite(entry.ItemId, null));
                }
            });
        }

        Raise(new SyncNotification.StatusChanged(vault.Id));
    }

    /// <summary>Writers seal only under the current key (§8.4): an entry from before a rotation is sealed again.</summary>
    private OutboxRecord? Reseal(OutboxRecord entry, VaultRuntime vault)
    {
        if (entry.Blob is null || vault.CurrentKey is not { } key || key.KeyVersion == entry.KeyVersion)
        {
            return entry;
        }

        if (ItemCodec.TryOpen(entry.Blob, entry.ItemId, vault.Id, vault.Keys, entry.KeyVersion) is not { } document)
        {
            return null;
        }

        var resealed = entry with { KeyVersion = key.KeyVersion, Blob = ItemCodec.Seal(document, entry.ItemId, vault.Id, key) };
        _cache.UpdateOutbox(resealed);
        return resealed;
    }
}
