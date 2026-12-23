using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

// Grants (docs/E2E.md §6): which vault keys this device opens.
public sealed partial class SyncedVaultRepository
{
    private const string GrantDoesNotOpen = "The vault key does not open.";

    /// <summary>
    /// The user's own key for a self-grant, else the pin about the granter, opened only under its own label. Without a pin the
    /// grant is not trusted.
    /// </summary>
    private VaultKey OpenGrant(GrantRecord record, ObjectId vaultId)
    {
        var grant = record.Grant;
        VaultTrustAnchor anchor;
        if (grant.GranterId == _context.UserId)
        {
            anchor = VaultTrustAnchor.SelfGranted;
        }
        else
        {
            var pin = record.Pin ?? throw new VaultCryptoException(VaultCryptoError.UntrustedGranter);
            anchor = VaultTrustAnchor.GranterPin(pin.Pin, pin.Kind, grant.GranterId, _context.AccountKey);
        }

        return grant.ToCrypto().Open(vaultId, _context.IdentityKey, _context.UserId, anchor);
    }

    /// <summary>
    /// Older versions too: items and unsent changes sealed before a rotation still open after a restart. Each opens with the pin
    /// it was accepted with, whatever became of that pin since.
    /// </summary>
    private void OpenCachedGrants(VaultRuntime vault)
    {
        foreach (var record in _cache.GetGrants(vault.Id))
        {
            try
            {
                AddKey(vault, OpenGrant(record, vault.Id));
            }
            catch (Exception exception) when (exception is VaultCryptoException or SyncException)
            {
                // The vault shows why below when it is the current one; an older one only hides what needs it.
            }
        }

        vault.Phase = vault switch
        {
            { Info.Me.State: ApiMemberState.Pending } => VaultPhase.WaitingForAccess,
            { CurrentKey: not null } => VaultPhase.Offline,
            _ => VaultPhase.Syncing, // Online, the refresh opens the grant again and says what is wrong with it.
        };
    }

    private GrantRecord WithPin(ApiVaultGrant grant, ObjectId vaultId) =>
        new(grant, grant.GranterId == _context.UserId ? null : _cache.GetPin(vaultId, grant.GranterId));

    /// <summary>
    /// Opens the member's current grant and applies the <c>localMaxKeyVersion</c> rule. Every failure becomes the phase the
    /// user sees.
    /// </summary>
    /// <param name="vault">The vault, with its new server record.</param>
    /// <param name="problem">From <see cref="FindGrantProblemAsync"/>: do not even open it.</param>
    private void AcceptGrant(VaultRuntime vault, VaultPhase? problem)
    {
        vault.Phase = Accept();
        VaultPhase Accept()
        {
            if (vault.Info.Me.State == ApiMemberState.Pending)
            {
                return VaultPhase.WaitingForAccess;
            }

            if (problem is not null)
            {
                return problem;
            }

            if (vault.Info.Me.Grant is not { } grant)
            {
                return VaultPhase.WaitingForKey;
            }

            var record = WithPin(grant, vault.Id);
            VaultKey key;
            try
            {
                key = OpenGrant(record, vault.Id);
            }
            catch (VaultCryptoException exception) when (exception.Error == VaultCryptoError.UntrustedGranter)
            {
                return VaultPhase.GranterKeyChanged(grant.GranterId);
            }
            catch (Exception exception) when (exception is VaultCryptoException or SyncException)
            {
                return VaultPhase.Error(GrantDoesNotOpen);
            }

            long highest;
            try
            {
                highest = KeyVersionPolicy.AcceptGrant(grant.KeyVersion, vault.LocalMaxKeyVersion);
                _cache.SaveGrant(record, vault.Id);
            }
            catch (VaultCryptoException)
            {
                key.Dispose();
                return VaultPhase.KeyRolledBack;
            }
            catch
            {
                key.Dispose();
                throw;
            }

            AddKey(vault, key);
            vault.LocalMaxKeyVersion = highest;
            return vault.Phase.Kind is VaultPhaseKind.Synced or VaultPhaseKind.Offline or VaultPhaseKind.Rotating
                ? vault.Phase
                : VaultPhase.Syncing;
        }
    }

    private static void AddKey(VaultRuntime vault, VaultKey key)
    {
        vault.Keys.Remove(key.KeyVersion, out var previous);
        previous?.Dispose();
        vault.Keys[key.KeyVersion] = key;
    }

    /// <summary>
    /// Before a grant of someone else is opened: the granter must be an owner or manager now, and this device must hold a pin
    /// about them, which is made on first use. Returns what to show instead of opening it, or <c>null</c>.
    /// </summary>
    private async Task<VaultPhase?> FindGrantProblemAsync(ApiVault info, CancellationToken cancellationToken)
    {
        if (info.Me.State != ApiMemberState.Active || info.Me.Grant is not { } grant || grant.GranterId == _context.UserId)
        {
            return null;
        }

        try
        {
            var members = await _api.GetMembersAsync(info.Id, cancellationToken);
            var granter = members.FirstOrDefault(member => member.UserId == grant.GranterId);
            if (granter is null || !granter.Role.IsManagerOrAbove())
            {
                return VaultPhase.Error("The vault key was granted by someone who cannot grant it.");
            }

            var (state, _) = await ResolveKeyAsync(granter, info.Id, cancellationToken);
            return state switch
            {
                SubjectKeyState.Usable => null,
                SubjectKeyState.Changed => VaultPhase.GranterKeyChanged(grant.GranterId),
                _ => VaultPhase.Error("The vault key was granted by someone without a security key."),
            };
        }
        catch (ApiException exception) when (exception.RetryAfter is null)
        {
            return VaultPhase.Error(exception.Message);
        }
    }
}
