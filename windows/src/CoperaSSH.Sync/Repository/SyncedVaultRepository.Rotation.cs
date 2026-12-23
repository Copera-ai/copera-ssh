using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

// What an owner's or manager's app does for the others: new keys (docs/E2E.md §9.2) and grants (docs/E2E-vaults.md §6.6).
public sealed partial class SyncedVaultRepository
{
    private const int MaxRotationAttempts = 4;

    /// <summary>
    /// Seals every item again under a new key and grants it to every active member. It happens by itself when someone loses
    /// access; this is "Rotate keys now".
    /// </summary>
    public Task RotateKeysAsync(ObjectId vaultId) =>
        ExclusiveAsync(cancellationToken => RotateAsync(RequireManager(vaultId), cancellationToken));

    /// <summary>A failure shows on its vault and is tried again on the next round.</summary>
    private async Task RotatePendingVaultsAsync(CancellationToken cancellationToken)
    {
        foreach (var vault in ActiveVaults().Where(vault => vault.CanManage && vault.Info.RotationPending))
        {
            try
            {
                await RotateAsync(vault, cancellationToken);
            }
            catch (Exception exception) when (exception is SyncException or ApiException { RetryAfter: null })
            {
                // Its phase says it. The other vaults go on.
            }
        }
    }

    private async Task RotateAsync(VaultRuntime vault, CancellationToken cancellationToken)
    {
        try
        {
            for (var attempt = 0; attempt < MaxRotationAttempts; attempt++)
            {
                if (await TryRotateAsync(vault, cancellationToken))
                {
                    if (vault.Phase.Kind is VaultPhaseKind.Rotating or VaultPhaseKind.Syncing)
                    {
                        SetPhase(vault, VaultPhase.Synced);
                    }

                    return; // Any other phase is what the new grant or the pull had to say.
                }
            }

            throw new SyncException(SyncError.RotationFailed);
        }
        catch (VaultCryptoException exception)
        {
            ShowFailure(SyncException.MessageFor(SyncError.RotationFailed));
            throw new SyncException(SyncError.RotationFailed, exception.Code, exception);
        }
        catch (Exception exception) when (exception is SyncException or ApiException { RetryAfter: null })
        {
            ShowFailure(exception.Message);
            throw;
        }
        catch when (vault.Phase.Kind == VaultPhaseKind.Rotating)
        {
            SetPhase(vault, VaultPhase.Syncing); // Tried again later, or finished by another manager: the next round tells.
            throw;
        }

        void ShowFailure(string message)
        {
            if (!vault.Phase.IsBlocked && vault.Phase.Kind != VaultPhaseKind.WaitingForKey)
            {
                SetPhase(vault, VaultPhase.Error(message));
            }
        }
    }

    /// <summary>One try from a fresh sync. False when the vault changed under it.</summary>
    private async Task<bool> TryRotateAsync(VaultRuntime vault, CancellationToken cancellationToken)
    {
        await RefreshVaultAsync(vault, cancellationToken);
        await PullAsync(vault, cancellationToken);
        await PushOutboxAsync(cancellationToken);
        if (!vault.CanManage)
        {
            throw new SyncException(SyncError.NotManager);
        }

        if (!vault.HasCurrentKey || vault.Phase.IsBlocked)
        {
            throw new SyncException(SyncError.VaultKeyUnavailable);
        }

        SetPhase(vault, VaultPhase.Rotating);
        var (recipients, parked) = await FindRecipientsAsync(vault, cancellationToken);
        List<ItemRecord> items;
        lock (_state)
        {
            items = [.. _cache.GetItems(vault.Id).Where(item => !item.IsDeleted)];
        }

        var readable = items.Where(item => Authenticates(item, vault)).Select(item => new SealedItem(item.Id, item.KeyVersion, item.Blob!));
        var rotation = VaultRotation.Rotate(vault.Id, vault.CurrentKey!, readable, recipients, _context.IdentityKey, _context.UserId);
        rotation.VaultKey.Dispose(); // Read again from this user's own new grant.
        var resealed = rotation.Items.ToDictionary(item => item.Id, item => item.Blob);
        var request = new ApiRotateVaultRequest(
            vault.Info.KeyVersion, vault.Info.KeyVersion + 1, [.. rotation.Grants.Select(grant => grant.ToApi())], parked,
            [
                // One that does not open is carried with the blob it has: it must not keep a removed member's key in use (§9.2).
                .. items.Select(item => new ApiRotateItem(
                    item.Id.ToString(), item.Rev, Base64Url.Encode(resealed.GetValueOrDefault(item.Id) ?? item.Blob!))),
            ]);
        try
        {
            await _api.RotateVaultAsync(vault.Id, request, _context.Proof, cancellationToken);
        }
        catch (ApiException exception) when (exception.Code is ApiErrorCode.VersionConflict or ApiErrorCode.KeyVersionMismatch)
        {
            return false;
        }
        catch (ApiException exception) when (exception.Code == ApiErrorCode.RotationMismatch)
        {
            ReadAgain(vault); // The list must cover every live item.
            return false;
        }

        await RefreshVaultAsync(vault, cancellationToken);
        await PullAsync(vault, cancellationToken);
        return true;
    }

    private static bool Authenticates(ItemRecord item, VaultRuntime vault)
    {
        using var padded = item.KeyVersion == vault.CurrentKey!.KeyVersion
            ? ItemCodec.TryOpenPadded(new SealedVersion(item.KeyVersion, item.Blob!), item.Id, vault.Id, vault.Keys)
            : null;
        return padded is not null;
    }

    /// <summary>The next pull starts from the beginning. What is cached stays meanwhile.</summary>
    private void ReadAgain(VaultRuntime vault)
    {
        lock (_state)
        {
            _cache.SaveVault(RecordOf(vault) with { Cursor = 0 });
            vault.Cursor = 0;
        }
    }

    /// <summary>
    /// Every active member, with the key pinned for them. One whose key changed gets no grant and goes back to pending,
    /// except the owner, whom nobody may park, and a manager, whom only the owner may: then the rotation stops.
    /// </summary>
    private async Task<(List<RotationRecipient> Recipients, List<ObjectId> Parked)> FindRecipientsAsync(
        VaultRuntime vault, CancellationToken cancellationToken)
    {
        List<RotationRecipient> recipients = [];
        List<ObjectId> parked = [];
        foreach (var member in await _api.GetMembersAsync(vault.Id, cancellationToken))
        {
            if (member.State != ApiMemberState.Active)
            {
                continue;
            }

            var (state, publicKey) = await ResolveKeyAsync(member, vault.Id, cancellationToken);
            if (state == SubjectKeyState.Usable)
            {
                recipients.Add(new RotationRecipient(member.UserId, publicKey));
            }
            else if (member.Role == ApiRole.Owner || (member.Role == ApiRole.Manager && !vault.IsOwner))
            {
                throw new SyncException(SyncError.SecurityKeyChanged) { UserId = member.UserId };
            }
            else
            {
                parked.Add(member.UserId);
            }
        }

        return (recipients, parked);
    }

    /// <summary>Gives the vault key to every pending member who has keys. Those whose key changed are skipped.</summary>
    private async Task GrantPendingMembersAsync(CancellationToken cancellationToken)
    {
        foreach (var vault in ActiveVaults().Where(vault => vault.CanManage && vault.HasCurrentKey && vault.Info is
        { Kind: ApiVaultKind.Shared, RotationPending: false, PendingCount: > 0 }))
        {
            try
            {
                if (await GrantPendingMembersAsync(vault, cancellationToken))
                {
                    await RefreshVaultAsync(vault, cancellationToken);
                }
            }
            catch (ApiException exception) when (exception.RetryAfter is null)
            {
                SetPhase(vault, VaultPhase.Error(exception.Message)); // The other vaults go on.
            }
        }
    }

    /// <summary>True when the vault has to be fetched again.</summary>
    private async Task<bool> GrantPendingMembersAsync(VaultRuntime vault, CancellationToken cancellationToken)
    {
        var changed = false;
        foreach (var member in await _api.GetMembersAsync(vault.Id, cancellationToken))
        {
            if (member is not { State: ApiMemberState.Pending, IdentityPublicKey: not null })
            {
                continue;
            }

            var (state, publicKey) = await ResolveKeyAsync(member, vault.Id, cancellationToken);
            if (state != SubjectKeyState.Usable)
            {
                continue;
            }

            var grant = VaultGrant.Create(vault.CurrentKey!, vault.Id, _context.IdentityKey, _context.UserId, member.UserId, publicKey);
            try
            {
                await _api.GrantMemberAsync(vault.Id, member.UserId, grant.ToApi(), _context.Proof, cancellationToken);
            }
            catch (ApiException exception) when (exception.Code is ApiErrorCode.KeyVersionMismatch or ApiErrorCode.RotationPending)
            {
                return true; // The key of every other grant is old too.
            }
            catch (ApiException exception) when (exception.Code is ApiErrorCode.MemberState or ApiErrorCode.KeysNotSetUp or ApiErrorCode.NotFound)
            {
                // Someone else granted them, or they left.
            }

            changed = true;
        }

        return changed;
    }
}
