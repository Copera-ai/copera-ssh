using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

// From the server: docs/E2E.md §8.4.
public sealed partial class SyncedVaultRepository
{
    /// <summary>
    /// Pulls every change after the cursor. An item under a newer key than ours stops it there: the member record is fetched
    /// once more and its grant opened, and if that does not help the vault waits for its key with the cursor before the item.
    /// </summary>
    private async Task PullAsync(VaultRuntime vault, CancellationToken cancellationToken)
    {
        if (vault.IsRemoved || vault.CurrentKey is null || vault.Phase.IsBlocked
            || (vault.Phase.Kind == VaultPhaseKind.Error && !vault.HasCurrentKey))
        {
            return;
        }

        var refreshed = false;
        while (true)
        {
            var cursor = vault.Cursor;
            ApiChanges page;
            try
            {
                page = await _api.GetChangesAsync(vault.Id, cursor, cancellationToken: cancellationToken);
            }
            catch (ApiException exception) when (exception.Code is ApiErrorCode.NotFound or ApiErrorCode.Forbidden)
            {
                RequestSync(refresh: true);
                return;
            }

            if (vault.Phase.Kind is VaultPhaseKind.Error or VaultPhaseKind.Offline || (page.HasMore && vault.Phase.Kind == VaultPhaseKind.Synced))
            {
                SetPhase(vault, VaultPhase.Syncing); // Not for the usual page or none: that would only flicker.
            }

            if (ApplyPage(vault, page))
            {
                if (refreshed)
                {
                    SetPhase(vault, VaultPhase.WaitingForKey);
                    return;
                }

                refreshed = true;
                await RefreshVaultAsync(vault, cancellationToken);
                if (vault.Phase.IsBlocked)
                {
                    return;
                }
            }
            else if (!page.HasMore || vault.Cursor <= cursor)
            {
                break;
            }
        }

        if (!vault.HasCurrentKey)
        {
            SetPhase(vault, VaultPhase.WaitingForKey); // Rotated, with nothing written since: this device cannot write either.
        }
        else if (vault.Phase.Kind == VaultPhaseKind.WaitingForKey)
        {
            SetPhase(vault, VaultPhase.Syncing);
        }
    }

    /// <summary>One vault again, with a newer grant when there is one (§6.4, §9.3).</summary>
    internal async Task RefreshVaultAsync(VaultRuntime vault, CancellationToken cancellationToken) =>
        await UpdateVaultAsync(await _api.GetVaultAsync(vault.Id, cancellationToken), position: null, cancellationToken);

    /// <summary>
    /// Applies a page at once: items, unsent edits rebased on them, cursor. A stale item is never applied, and one that does not
    /// open is kept apart from the last version that did. True when one needs a newer grant than this device holds: the cursor
    /// stops before it. The memory follows once the page is stored, so one that could not be is pulled again.
    /// </summary>
    private bool ApplyPage(VaultRuntime vault, ApiChanges page)
    {
        lock (_state)
        {
            var cursor = page.Cursor;
            var needsNewerGrant = false;
            var changed = false;
            var hasReleased = false;
            _cache.InTransaction(() =>
            {
                foreach (var envelope in page.Items)
                {
                    if (!ItemId.TryParse(envelope.Id, out var itemId))
                    {
                        continue;
                    }

                    var known = _cache.GetItem(vault.Id, itemId);
                    if (known?.Rev >= envelope.Rev)
                    {
                        continue;
                    }

                    JsonObject? document = null;
                    var received = new ItemRecord(itemId, envelope.Rev, envelope.Seq, envelope.KeyVersion, Blob: null);
                    if (!envelope.Deleted)
                    {
                        switch (Classify(vault, envelope))
                        {
                            case null:
                                continue;
                            case ItemReadiness.AwaitingNewerGrant:
                                needsNewerGrant = true;
                                cursor = envelope.Seq - 1;
                                break;
                        }

                        if (needsNewerGrant)
                        {
                            break;
                        }

                        received = received with { Blob = (envelope.Blob is null ? null : Base64Url.Decode(envelope.Blob)) ?? [] };
                        document = ItemCodec.TryOpen(received.Readable, itemId, vault.Id, vault.Keys);
                        if (document is null)
                        {
                            received = received with { IsUnreadable = true, LastReadable = known?.Readable };
                        }
                    }

                    if (_cache.GetOutboxEntry(vault.Id, itemId) is { } entry)
                    {
                        Rebase(vault, entry, WasSent(vault, received) ? received : known, received, document);
                    }

                    _cache.SaveItem(vault.Id, received);
                    _cache.DeleteSent(vault.Id, itemId); // Settled: nothing sent before can still be applied over this version.
                    changed = true;
                }

                hasReleased = changed && _cache.ReleaseMoves();
                if (cursor > vault.Cursor)
                {
                    _cache.SaveVault(RecordOf(vault) with { Cursor = cursor });
                }
            });
            vault.Cursor = Math.Max(vault.Cursor, cursor);
            if (hasReleased)
            {
                RequestSync();
            }

            if (changed)
            {
                RebuildSnapshot(vault);
                RaiseChanged(vault.Id);
                Raise(new SyncNotification.StatusChanged(vault.Id));
            }
            else
            {
                RebuildIfNeeded(vault);
            }

            return needsNewerGrant;
        }
    }

    /// <summary><c>null</c> for a stale item: from a removed member, or a server that went back in time.</summary>
    private static ItemReadiness? Classify(VaultRuntime vault, ApiItemEnvelope envelope)
    {
        try
        {
            var readiness = KeyVersionPolicy.ClassifyItem(envelope.KeyVersion, vault.Info.KeyVersion, vault.LocalMaxKeyVersion);
            return vault.Keys.ContainsKey(envelope.KeyVersion) ? readiness : ItemReadiness.AwaitingNewerGrant;
        }
        catch (VaultCryptoException)
        {
            return null;
        }
    }

    /// <summary>
    /// The server has a version this device sent and got no answer about (§8.5). By plaintext: a rotation seals the same bytes
    /// again.
    /// </summary>
    private bool WasSent(VaultRuntime vault, ItemRecord received)
    {
        var sent = _cache.GetSent(vault.Id, received.Id);
        if (sent.Count == 0 || received.IsDeleted || received.IsUnreadable)
        {
            return false;
        }

        return sent.Any(version => ItemCodec.SamePlaintext(version, received.Readable!, received.Id, vault.Id, vault.Keys));
    }

    /// <summary>
    /// Puts an unsent edit, waiting or refused, on top of a newer server version. The edit wins on the fields it changed; it
    /// brings a deleted item back; a local delete stays a delete.
    /// </summary>
    /// <param name="vault">The vault.</param>
    /// <param name="entry">The edit.</param>
    /// <param name="source">The server version it was made on.</param>
    /// <param name="received">The newer one.</param>
    /// <param name="remote">Its content; <c>null</c> when it is deleted or does not open.</param>
    private void Rebase(VaultRuntime vault, OutboxRecord entry, ItemRecord? source, ItemRecord received, JsonObject? remote)
    {
        if (entry is { Yields: true, Blob: not null } && !IsSamePlaintext(vault, source, received))
        {
            _cache.DeleteOutbox(entry.RowId); // Nobody knows which side is newer: what is in the account stays.
            return;
        }

        var rebased = entry with { BaseRev = received.Rev, Edits = entry.Edits + 1 };
        var behind = rebased with { IsBehind = true, Base = entry.IsBehind ? entry.Base : source?.Readable };
        if (entry.Blob is null)
        {
            if (received.IsDeleted)
            {
                _cache.DeleteOutbox(entry.RowId); // Deleted on both sides.
            }
            else
            {
                _cache.UpdateOutbox(rebased);
            }

            return;
        }

        if (received.IsUnreadable)
        {
            // Sending it would replace what someone else wrote and this app cannot show: a person decides (§8.4), once for
            // each version. A rotation keeps the same one.
            var isNew = source is not { IsUnreadable: true, Blob: { } known } || !ItemCodec.SamePlaintext(
                new SealedVersion(source.KeyVersion, known), new SealedVersion(received.KeyVersion, received.Blob!), received.Id, vault.Id,
                vault.Keys);
            _cache.UpdateOutbox(!isNew ? rebased : behind with
            {
                State = entry.State == OutboxState.Pending ? OutboxState.Unreadable : entry.State,
            });
            return;
        }

        if (entry is { State: OutboxState.Unreadable } or { State: OutboxState.TooLarge, IsBehind: true })
        {
            behind = behind with { State = OutboxState.Pending }; // This version may be the one it goes with.
        }

        Merge(vault, behind, remote);
    }

    /// <summary>The same version, which a rotation may have sealed again.</summary>
    private static bool IsSamePlaintext(VaultRuntime vault, ItemRecord? source, ItemRecord received) =>
        received is { IsDeleted: false, IsUnreadable: false } && source?.Readable is { } known
        && ItemCodec.SamePlaintext(known, received.Readable!, received.Id, vault.Id, vault.Keys);

    /// <summary>Merges a change that is behind with the cached version of its item, when that one opens.</summary>
    private void MergeAgain(VaultRuntime vault, OutboxRecord entry, ItemRecord? server)
    {
        var remote = ItemCodec.TryOpen(server?.Readable, entry.ItemId, vault.Id, vault.Keys);
        if (server is { IsUnreadable: true })
        {
            _cache.UpdateOutbox(entry with { State = OutboxState.Unreadable });
        }
        else if (remote is null && server is { IsDeleted: false })
        {
            _cache.UpdateOutbox(entry); // Its key is not here.
        }
        else
        {
            Merge(vault, entry, remote);
        }
    }

    /// <summary>
    /// Stores a change that is behind on top of <paramref name="remote"/>. It stays behind, with the version it was made on, when
    /// a key is missing or both sides together do not fit.
    /// </summary>
    private void Merge(VaultRuntime vault, OutboxRecord entry, JsonObject? remote)
    {
        var local = ItemCodec.TryOpen(entry.Blob, entry.ItemId, vault.Id, vault.Keys, entry.KeyVersion);
        var before = ItemCodec.TryOpen(entry.Base, entry.ItemId, vault.Id, vault.Keys);
        if (local is null || (before is null && entry.Base is not null) || vault.CurrentKey is not { } key)
        {
            _cache.UpdateOutbox(entry);
            return;
        }

        var merged = remote is null ? local : ItemCodec.Merge(before, local, remote);
        if (ItemCodec.SameFields(merged, remote))
        {
            _cache.DeleteOutbox(entry.RowId);
            return;
        }

        try
        {
            var blob = ItemCodec.Seal(merged, entry.ItemId, vault.Id, key);
            _cache.UpdateOutbox(entry with { KeyVersion = key.KeyVersion, Blob = blob, IsBehind = false, Base = null });
        }
        catch (SyncException exception) when (exception.Error == SyncError.ItemTooLarge)
        {
            _cache.UpdateOutbox(entry with { State = OutboxState.TooLarge }); // Each side fits, both together do not.
        }
    }
}
