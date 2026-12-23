namespace CoperaSSH.Crypto.Tests;

/// <summary>Security codes, grants, pins and rotation between two members.</summary>
public class MemberFlowTests
{
    private readonly IdentityKey _owner = Fixed.Owner();
    private readonly IdentityKey _invitee = Fixed.Invitee();
    private readonly AccountKey _ownerAccount = Fixed.Account();
    private readonly AccountKey _inviteeAccount = Fixed.InviteeAccount();

    [Fact]
    public void Verified_members_exchange_a_vault_key()
    {
        var (inviteeSide, ownerSide) = Round();
        var (reveal, code) = inviteeSide.ReceiveOwnerNonce(ownerSide.OwnerNonce);
        Assert.Equal(code, ownerSide.ReceiveInviteeNonce(reveal));
        using var vaultKey = Fixed.Vault();
        var (grant, memberPin) = ownerSide.Complete(vaultKey, Fixed.OwnerId, _ownerAccount);
        var ownerPin = inviteeSide.ConfirmOwnerPin(_inviteeAccount);
        Assert.Equal(_invitee.PublicKey, Pin.Open(memberPin, PinKind.Verified, _ownerAccount, Fixed.VaultId, Fixed.InviteeId));

        VaultKey Open(VaultGrant value, VaultTrustAnchor anchor) => value.Open(Fixed.VaultId, _invitee, Fixed.InviteeId, anchor);
        var trusted = VaultTrustAnchor.OwnerPin(ownerPin, Fixed.OwnerId, _inviteeAccount);
        Assert.Equal(Fixed.Vk, Open(grant, trusted).Key.Span);

        var forgedPin = Pin.Create(PinKind.Verified, _ownerAccount, Fixed.VaultId, Fixed.OwnerId, _owner.PublicKey);
        foreach (var pin in new[] { null, [0x01, 0x02], forgedPin })
        {
            Fixed.Fails("untrusted-granter", () => Open(grant, VaultTrustAnchor.OwnerPin(pin, Fixed.OwnerId, _inviteeAccount)));
        }

        Fixed.Fails("untrusted-granter", () => Open(grant, VaultTrustAnchor.SelfGranted));
        using var impostor = IdentityKey.Generate();
        var forgedGrant = VaultGrant.Create(vaultKey, Fixed.VaultId, impostor, Fixed.OwnerId, Fixed.InviteeId, _invitee.PublicKey);
        Fixed.Fails("untrusted-granter", () => Open(forgedGrant, trusted));
        Fixed.Fails("invalid-input", () => grant.Open(Fixed.VaultId, _invitee, Fixed.OwnerId, trusted));
    }

    [Fact]
    public void A_new_vault_is_granted_to_its_owner()
    {
        var (vaultId, vaultKey, grant) = VaultSetup.Create(_owner, Fixed.OwnerId);
        Assert.Equal(1, vaultKey.KeyVersion);
        var opened = grant.Open(vaultId, _owner, Fixed.OwnerId, VaultTrustAnchor.SelfGranted);
        Assert.True(opened.Key.ContentEquals(vaultKey.Key));
        Fixed.Fails("authentication", () => grant.Open(Fixed.OtherVaultId, _owner, Fixed.OwnerId, VaultTrustAnchor.SelfGranted));
    }

    [Theory]
    [InlineData(PinKind.Verified, PinKind.Tofu)]
    [InlineData(PinKind.Tofu, PinKind.Verified)]
    public void A_grant_opens_only_with_the_pin_and_kind_of_its_granter(PinKind kind, PinKind otherKind)
    {
        using var vaultKey = Fixed.Vault(3);
        var grant = VaultGrant.Create(vaultKey, Fixed.VaultId, _owner, Fixed.OwnerId, Fixed.InviteeId, _invitee.PublicKey);
        var pin = Pin.Create(kind, _inviteeAccount, Fixed.VaultId, Fixed.OwnerId, _owner.PublicKey);
        VaultKey Open(byte[]? value, PinKind pinKind, ObjectId granter) => grant.Open(
            Fixed.VaultId, _invitee, Fixed.InviteeId, VaultTrustAnchor.GranterPin(value, pinKind, granter, _inviteeAccount));
        Assert.Equal(Fixed.Vk, Open(pin, kind, Fixed.OwnerId).Key.Span);
        Fixed.Fails("untrusted-granter", () => Open(pin, otherKind, Fixed.OwnerId));
        Fixed.Fails("untrusted-granter", () => Open(pin, kind, Fixed.DeviceA));
        Fixed.Fails("untrusted-granter", () => Open(null, kind, Fixed.OwnerId));
    }

    [Fact]
    public void A_swapped_invitee_key_is_caught()
    {
        using var attacker = IdentityKey.Generate();
        var (honest, _) = Round();
        var mismatched = new InvitationOwner(
            Fixed.InviteId, Fixed.VaultId, Fixed.InviteeId, attacker.PublicKey, honest.Commitment, _owner);
        var (honestReveal, honestCode) = honest.ReceiveOwnerNonce(mismatched.OwnerNonce);
        Fixed.Fails("commitment", () => mismatched.ReceiveInviteeNonce(honestReveal));

        // Even with a commitment made for the attacker's key, the two codes differ.
        var attackerSide = new InvitationInvitee(Fixed.InviteId, Fixed.VaultId, Fixed.OwnerId, _owner.PublicKey, attacker);
        var ownerView = new InvitationOwner(
            Fixed.InviteId, Fixed.VaultId, Fixed.InviteeId, attacker.PublicKey, attackerSide.Commitment, _owner, mismatched.OwnerNonce);
        var (attackerReveal, _) = attackerSide.ReceiveOwnerNonce(ownerView.OwnerNonce);
        Assert.NotEqual(honestCode, ownerView.ReceiveInviteeNonce(attackerReveal));
    }

    [Fact]
    public void Verification_steps_are_single_shot()
    {
        using var vaultKey = Fixed.Vault();
        var (inviteeSide, ownerSide) = Round();
        Fixed.Fails("invalid-input", () => inviteeSide.ConfirmOwnerPin(_inviteeAccount));
        Fixed.Fails("invalid-input", () => ownerSide.Complete(vaultKey, Fixed.OwnerId, _ownerAccount));
        var (reveal, _) = inviteeSide.ReceiveOwnerNonce(ownerSide.OwnerNonce);
        Fixed.Fails("invalid-input", () => inviteeSide.ReceiveOwnerNonce(new byte[32]));
        ownerSide.ReceiveInviteeNonce(reveal);
        Fixed.Fails("invalid-input", () => ownerSide.ReceiveInviteeNonce(reveal));
        ownerSide.Complete(vaultKey, Fixed.OwnerId, _ownerAccount);
        Fixed.Fails("invalid-input", () => ownerSide.Complete(vaultKey, Fixed.OwnerId, _ownerAccount));
    }

    [Fact]
    public void Rotation_reseals_raw_bytes_and_grants_everyone()
    {
        using var current = Fixed.Vault();
        var cipher = new ItemCipher(Fixed.VaultId, current);
        // A payload this client cannot even parse, or whose padding it does not know, survives untouched.
        using var opaque = ItemPadding.Pad("not json at all"u8);
        var unpadded = Enumerable.Repeat((byte)0xFF, ItemPadding.Block).ToArray();
        SealedItem[] items =
        [
            cipher.Seal(Fixed.Plaintext("""{"kind":"host","address":"a"}"""), Fixed.Item),
            cipher.SealPadded(opaque.Span, Fixed.OtherItem),
            cipher.SealPadded(unpadded, Fixed.OtherItem),
        ];
        Fixed.Fails("padding", () => cipher.Open(items[2]));
        var memberPin = Pin.Create(PinKind.Tofu, _ownerAccount, Fixed.VaultId, Fixed.InviteeId, _invitee.PublicKey);
        var result = VaultRotation.Rotate(
            Fixed.VaultId, current, items,
            [
                new RotationRecipient(Fixed.OwnerId, _owner.PublicKey),
                RotationRecipient.Pinned(Fixed.InviteeId, memberPin, PinKind.Tofu, _ownerAccount, Fixed.VaultId),
            ],
            _owner, Fixed.OwnerId);

        Assert.Equal(2, result.VaultKey.KeyVersion);
        Assert.False(result.VaultKey.Key.ContentEquals(current.Key));
        Assert.True(new ItemCipher(Fixed.VaultId, result.VaultKey).OpenPadded(result.Items[1]).ContentEquals(opaque));
        using var resealed = new ItemCipher(Fixed.VaultId, result.VaultKey).OpenPadded(result.Items[2]);
        Assert.Equal(unpadded, resealed.Span.ToArray());
        Fixed.Fails("invalid-input", () => cipher.OpenPadded(result.Items[0]));
        using var oldKeyRelabelled = Fixed.Vault(2);
        Fixed.Fails("authentication", () => new ItemCipher(Fixed.VaultId, oldKeyRelabelled).OpenPadded(result.Items[0]));

        var ownerPin = Pin.Create(PinKind.Verified, _inviteeAccount, Fixed.VaultId, Fixed.OwnerId, _owner.PublicKey);
        var opened = result.Grants[1].Open(
            Fixed.VaultId, _invitee, Fixed.InviteeId, VaultTrustAnchor.OwnerPin(ownerPin, Fixed.OwnerId, _inviteeAccount));
        Assert.True(opened.Key.ContentEquals(result.VaultKey.Key));
        Assert.Equal(2, result.Grants[0].Open(Fixed.VaultId, _owner, Fixed.OwnerId, VaultTrustAnchor.SelfGranted).KeyVersion);
    }

    [Fact]
    public void Rotation_stops_at_an_item_that_does_not_open()
    {
        using var current = Fixed.Vault();
        var item = new ItemCipher(Fixed.OtherVaultId, current).Seal(Fixed.Plaintext("""{"kind":"host"}"""), Fixed.Item);
        Fixed.Fails("authentication", () => VaultRotation.Rotate(Fixed.VaultId, current, [item], [], _owner, Fixed.OwnerId));
    }

    [Fact]
    public void Writers_use_only_the_newest_key()
    {
        using var vaultKey = Fixed.Vault(2);
        KeyVersionPolicy.CheckWrite(vaultKey, 2);
        Fixed.Fails("stale-key-version", () => KeyVersionPolicy.CheckWrite(vaultKey, 3));
        Assert.Equal(4, KeyVersionPolicy.AcceptGrant(4, null));
    }

    private (InvitationInvitee Invitee, InvitationOwner Owner) Round()
    {
        var invitee = new InvitationInvitee(Fixed.InviteId, Fixed.VaultId, Fixed.OwnerId, _owner.PublicKey, _invitee);
        return (invitee, new InvitationOwner(Fixed.InviteId, Fixed.VaultId, Fixed.InviteeId, _invitee.PublicKey, invitee.Commitment, _owner));
    }
}
