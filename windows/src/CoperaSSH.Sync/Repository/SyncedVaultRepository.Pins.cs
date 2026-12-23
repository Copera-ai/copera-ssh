using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

// Pins (docs/E2E-vaults.md §7.5, §7.6): whose key this device trusts, chosen between what the server returns and what the
// device remembers.
public sealed partial class SyncedVaultRepository
{
    private enum SubjectKeyState
    {
        Usable,

        /// <summary>Not the pinned one, or a pin that must open and does not: stop granting and accepting.</summary>
        Changed,

        /// <summary>None published.</summary>
        Missing,
    }

    /// <summary>
    /// "Forget security key…", a person's way out of a changed key, on this PC only. Confirm it with: "[name]'s security key is
    /// not the one you accepted before. This should not happen, even when someone is removed and added again. Talk to [name]
    /// before you continue." They show as unverified afterwards. If they still show a changed key, the server holds a pin that
    /// does not match: they must be removed and added again.
    /// </summary>
    public Task ForgetSecurityKeyAsync(ObjectId vaultId, ObjectId userId) => ExclusiveAsync(_ =>
    {
        lock (_state)
        {
            _cache.DeletePin(vaultId, userId);
        }

        Raise(new SyncNotification.Membership(vaultId));
        RequestSync(refresh: true);
        return Task.CompletedTask;
    });

    /// <summary>
    /// The pin that <c>confirm</c> has just stored for a member: from now on this device goes by it, whatever the server
    /// returns.
    /// </summary>
    internal Task RememberVerifiedPinAsync(ObjectId vaultId, ObjectId subjectId, byte[] pin) => RunWithKeys(() =>
    {
        _cache.SavePin(vaultId, subjectId, new PinRecord(PinKind.Verified, pin));
        return true;
    });

    /// <summary>§7.1: the key in a verification must be the pinned one, when there is a pin.</summary>
    /// <exception cref="SyncException"><see cref="SyncError.SecurityKeyChanged"/>.</exception>
    internal async Task CheckPinnedKeyAsync(ObjectId vaultId, ObjectId userId, byte[] publicKey)
    {
        var members = await _api.GetMembersAsync(vaultId);
        var isChanged = await RunWithKeys(() =>
            ChoosePin(members.FirstOrDefault(member => member.UserId == userId)?.Pin, userId, vaultId)?.IsKeyChanged(publicKey) == true);
        if (isChanged)
        {
            throw new SyncException(SyncError.SecurityKeyChanged) { UserId = userId };
        }
    }

    /// <summary>
    /// The user compared codes with this member, on this device or another one: the pin that counts is a verified one, which
    /// only their own keys can make, and it is still the member's key.
    /// </summary>
    internal async Task<bool> IsVerifiedAsync(ObjectId vaultId, ObjectId userId)
    {
        IReadOnlyList<ApiMember> members;
        try
        {
            members = await _api.GetMembersAsync(vaultId);
        }
        catch (ApiException exception) when (exception.Code is ApiErrorCode.NotFound or ApiErrorCode.Forbidden or ApiErrorCode.PendingMember)
        {
            return false;
        }

        return members.FirstOrDefault(entry => entry.UserId == userId) is { } member
            && await RunWithKeys(() => DescribeMember(member, vaultId).KeyStatus == MemberKeyStatus.Verified);
    }

    /// <summary>
    /// The key to grant to, or to accept grants from. Only without any pin, on the server or remembered, the published key is
    /// pinned as <c>tofu</c> first (§7.6).
    /// </summary>
    private async Task<(SubjectKeyState State, byte[] PublicKey)> ResolveKeyAsync(
        ApiMember member, ObjectId vaultId, CancellationToken cancellationToken)
    {
        if (member.UserId == _context.UserId)
        {
            return (SubjectKeyState.Usable, _context.IdentityKey.PublicKey);
        }

        if (member.IdentityPublicKey is null || Base64Url.Decode(member.IdentityPublicKey) is not { } published)
        {
            return (SubjectKeyState.Missing, []);
        }

        ChosenPin? pin;
        lock (_state)
        {
            pin = ChoosePin(member.Pin, member.UserId, vaultId);
        }

        if (pin is not null)
        {
            return pin.IsKeyChanged(published) ? (SubjectKeyState.Changed, []) : (SubjectKeyState.Usable, published);
        }

        byte[] sealedPin;
        try
        {
            sealedPin = Pin.Create(PinKind.Tofu, _context.AccountKey, vaultId, member.UserId, published);
        }
        catch (VaultCryptoException)
        {
            return (SubjectKeyState.Missing, []); // Not a P-256 key.
        }

        await _api.PutPinAsync(vaultId, member.UserId, ApiPinKind.Tofu, Base64Url.Encode(sealedPin), _context.Proof, cancellationToken);
        lock (_state)
        {
            // One stored meanwhile, by a verification, counts more.
            pin = ChoosePin(null, member.UserId, vaultId);
            if (pin is null)
            {
                _cache.SavePin(vaultId, member.UserId, new PinRecord(PinKind.Tofu, sealedPin)); // What was sent, not the server's echo.
            }
        }

        return pin?.IsKeyChanged(published) == true ? (SubjectKeyState.Changed, []) : (SubjectKeyState.Usable, published);
    }

    /// <summary>
    /// The pin that counts, in the order of §7.5: a <c>verified</c> one of the server, the remembered one, a <c>tofu</c> one of
    /// the server. The server can hide a pin, so it is not asked to remember for this device. A pin that opens is remembered.
    /// <c>null</c> when there is none: trust on first use.
    /// </summary>
    /// <remarks>Needs the lock of the state.</remarks>
    private ChosenPin? ChoosePin(ApiPin? returned, ObjectId subjectId, ObjectId vaultId)
    {
        var fromServer = returned?.Kind.ToCrypto() is { } kind && Base64Url.Decode(returned.Pin) is { } bytes ? new PinRecord(kind, bytes) : null;
        if (returned?.Kind == ApiPinKind.Verified)
        {
            return Remember(PinKind.Verified);
        }

        if (_cache.GetPin(vaultId, subjectId) is { } remembered)
        {
            return new ChosenPin(remembered.Kind, OpenPin(remembered, subjectId, vaultId));
        }

        return Remember(PinKind.Tofu) is { PublicKey: not null } first ? first : null;

        ChosenPin Remember(PinKind expected)
        {
            var publicKey = fromServer is null ? null : OpenPin(fromServer, subjectId, vaultId);
            if (publicKey is not null)
            {
                _cache.SavePin(vaultId, subjectId, fromServer!);
            }

            return new ChosenPin(expected, publicKey);
        }
    }

    /// <summary>Opened only under the label of its kind: the other one is never tried.</summary>
    private byte[]? OpenPin(PinRecord pin, ObjectId subjectId, ObjectId vaultId)
    {
        try
        {
            return Pin.Open(pin.Pin, pin.Kind, _context.AccountKey, vaultId, subjectId);
        }
        catch (VaultCryptoException)
        {
            return null;
        }
    }

    private VaultMember DescribeMember(ApiMember member, ObjectId vaultId)
    {
        if (member.UserId == _context.UserId)
        {
            return new VaultMember(member, MemberKeyStatus.Me);
        }

        if (member.IdentityPublicKey is null || Base64Url.Decode(member.IdentityPublicKey) is not { } published)
        {
            return new VaultMember(member, MemberKeyStatus.NotSetUp);
        }

        return ChoosePin(member.Pin, member.UserId, vaultId) switch
        {
            { } pin when pin.IsKeyChanged(published) =>
                new VaultMember(member, MemberKeyStatus.KeyChanged) { CanForgetKey = _cache.GetPin(vaultId, member.UserId) is not null },
            { Kind: PinKind.Verified } => new VaultMember(member, MemberKeyStatus.Verified),
            _ => new VaultMember(member, MemberKeyStatus.Unverified),
        };
    }

    /// <param name="Kind">How the key was accepted.</param>
    /// <param name="PublicKey"><c>null</c> for a pin that must open and does not: that counts as a changed key.</param>
    private sealed record ChosenPin(PinKind Kind, byte[]? PublicKey)
    {
        internal bool IsKeyChanged(byte[] published) => PublicKey is null || Pin.Status(PublicKey, published) == PinStatus.KeyChanged;
    }
}
