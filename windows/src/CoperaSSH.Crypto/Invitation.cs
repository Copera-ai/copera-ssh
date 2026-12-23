using System.Security.Cryptography;

namespace CoperaSSH.Crypto;

/// <summary>
/// Commit-then-reveal exchange behind the security code of two members (docs/E2E.md §7, docs/E2E-vaults.md §7). In a
/// verification the initiator plays the "owner" (<c>nO</c>), the responder the "invitee" (<c>nI</c>, commitment), and
/// <c>inviteId</c> is the verification id.
/// </summary>
public static class Invitation
{
    /// <summary><c>SHA-256(L("invite-commit") ‖ inviteId ‖ vaultId ‖ IK_i_pub ‖ nI)</c>.</summary>
    public static byte[] Commitment(
        ObjectId inviteId, ObjectId vaultId, ReadOnlySpan<byte> inviteePublicKey, ReadOnlySpan<byte> inviteeNonce) =>
        Primitives.Hash(
            Primitives.HashDomain.InviteCommit, inviteId.ToByteArray(), vaultId.ToByteArray(),
            P256PublicKey.Validate(inviteePublicKey), ProtocolNonce(inviteeNonce, "invitee nonce"));

    /// <summary><c>commitment</c> on mismatch (constant-time).</summary>
    public static void VerifyCommitment(
        ReadOnlySpan<byte> commitment, ObjectId inviteId, ObjectId vaultId, ReadOnlySpan<byte> inviteePublicKey, ReadOnlySpan<byte> inviteeNonce)
    {
        if (!CryptographicOperations.FixedTimeEquals(Commitment(inviteId, vaultId, inviteePublicKey, inviteeNonce), commitment))
        {
            throw new VaultCryptoException(VaultCryptoError.Commitment);
        }
    }

    /// <summary>The 6-digit security code, shown as <c>"482 913"</c>.</summary>
    public static string SecurityCode(
        ObjectId inviteId, ObjectId vaultId, ReadOnlySpan<byte> ownerPublicKey, ReadOnlySpan<byte> inviteePublicKey,
        ReadOnlySpan<byte> ownerNonce, ReadOnlySpan<byte> inviteeNonce) =>
        Primitives.SixDigitCode(CodeDigest(inviteId, vaultId, ownerPublicKey, inviteePublicKey, ownerNonce, inviteeNonce));

    /// <summary><c>SHA-256(L("member-code") ‖ inviteId ‖ vaultId ‖ IK_o_pub ‖ IK_i_pub ‖ nO ‖ nI)</c>.</summary>
    internal static byte[] CodeDigest(
        ObjectId inviteId, ObjectId vaultId, ReadOnlySpan<byte> ownerPublicKey, ReadOnlySpan<byte> inviteePublicKey,
        ReadOnlySpan<byte> ownerNonce, ReadOnlySpan<byte> inviteeNonce) =>
        Primitives.Hash(
            Primitives.HashDomain.MemberCode, inviteId.ToByteArray(), vaultId.ToByteArray(),
            P256PublicKey.Validate(ownerPublicKey), P256PublicKey.Validate(inviteePublicKey),
            ProtocolNonce(ownerNonce, "owner nonce"), ProtocolNonce(inviteeNonce, "invitee nonce"));

    private static byte[] ProtocolNonce(ReadOnlySpan<byte> nonce, string what) =>
        Primitives.ExpectLength(nonce, Protocol.ProtocolNonceSize, what).ToArray();
}

/// <summary>
/// The invitee side of one round. Keeps <c>nI</c> and the owner key as first received; accepts exactly one <c>nO</c>.
/// "Start over" is a new instance.
/// </summary>
public sealed class InvitationInvitee
{
    private enum State
    {
        Accepted,
        Revealed,
        Pinned,
    }

    private readonly ObjectId _inviteId;
    private readonly ObjectId _vaultId;
    private readonly ObjectId _ownerId;
    private readonly byte[] _ownerPublicKey;
    private readonly byte[] _publicKey;
    private readonly byte[] _nonce;
    private readonly byte[] _commitment;
    private readonly Lock _gate = new();
    private State _state = State.Accepted;

    public InvitationInvitee(ObjectId inviteId, ObjectId vaultId, ObjectId ownerId, ReadOnlySpan<byte> ownerPublicKey, IdentityKey identityKey)
        : this(inviteId, vaultId, ownerId, ownerPublicKey, identityKey, RandomNumberGenerator.GetBytes(Protocol.ProtocolNonceSize))
    {
    }

    internal InvitationInvitee(
        ObjectId inviteId, ObjectId vaultId, ObjectId ownerId, ReadOnlySpan<byte> ownerPublicKey, IdentityKey identityKey, byte[] nonce)
    {
        ArgumentNullException.ThrowIfNull(identityKey);
        _inviteId = inviteId;
        _vaultId = vaultId;
        _ownerId = ownerId;
        _ownerPublicKey = P256PublicKey.Validate(ownerPublicKey);
        _publicKey = identityKey.PublicKey;
        _nonce = nonce;
        _commitment = Invitation.Commitment(inviteId, vaultId, _publicKey, nonce);
    }

    /// <summary>Sent when accepting, before the owner's nonce is known.</summary>
    public byte[] Commitment => [.. _commitment];

    /// <summary>After seeing <c>nO</c>: returns <c>nI</c> to reveal and the code to show. A second <c>nO</c> is refused.</summary>
    public (byte[] Reveal, string Code) ReceiveOwnerNonce(ReadOnlySpan<byte> ownerNonce)
    {
        var code = Invitation.SecurityCode(_inviteId, _vaultId, _ownerPublicKey, _publicKey, ownerNonce, _nonce);
        Advance(State.Accepted, State.Revealed, "owner nonce already received");
        return ([.. _nonce], code);
    }

    /// <summary>After "Codes match": the verified pin for the owner key this round's code covered.</summary>
    public byte[] ConfirmOwnerPin(AccountKey accountKey)
    {
        Advance(State.Revealed, State.Pinned, "no security code to confirm");
        return Pin.Create(PinKind.Verified, accountKey, _vaultId, _ownerId, _ownerPublicKey);
    }

    private void Advance(State from, State to, string error)
    {
        lock (_gate)
        {
            _state = _state == from ? to : throw VaultCryptoException.InvalidInput(error);
        }
    }
}

/// <summary>
/// The owner side of one round. Keeps <c>nO</c> and the invitee key and commitment as first received; verifies <c>nI</c>
/// before showing a code.
/// </summary>
public sealed class InvitationOwner
{
    private enum State
    {
        Responded,
        Revealed,
        Completed,
    }

    private readonly ObjectId _inviteId;
    private readonly ObjectId _vaultId;
    private readonly ObjectId _inviteeId;
    private readonly byte[] _inviteePublicKey;
    private readonly byte[] _commitment;
    private readonly IdentityKey _identityKey;
    private readonly byte[] _nonce;
    private readonly Lock _gate = new();
    private State _state = State.Responded;

    /// <summary>The identity key stays the caller's.</summary>
    public InvitationOwner(
        ObjectId inviteId, ObjectId vaultId, ObjectId inviteeId, ReadOnlySpan<byte> inviteePublicKey, ReadOnlySpan<byte> commitment,
        IdentityKey identityKey)
        : this(inviteId, vaultId, inviteeId, inviteePublicKey, commitment, identityKey, RandomNumberGenerator.GetBytes(Protocol.ProtocolNonceSize))
    {
    }

    internal InvitationOwner(
        ObjectId inviteId, ObjectId vaultId, ObjectId inviteeId, ReadOnlySpan<byte> inviteePublicKey, ReadOnlySpan<byte> commitment,
        IdentityKey identityKey, byte[] nonce)
    {
        ArgumentNullException.ThrowIfNull(identityKey);
        _inviteId = inviteId;
        _vaultId = vaultId;
        _inviteeId = inviteeId;
        _inviteePublicKey = P256PublicKey.Validate(inviteePublicKey);
        _commitment = Primitives.ExpectLength(commitment, Protocol.HashSize, "commitment").ToArray();
        _identityKey = identityKey;
        _nonce = nonce;
    }

    /// <summary><c>nO</c>, sent only after the commitment arrived.</summary>
    public byte[] OwnerNonce => [.. _nonce];

    /// <summary>
    /// Verifies <c>nI</c> against the commitment (<c>commitment</c>: abort and start over) and returns the code. Only one
    /// reveal per round.
    /// </summary>
    public string ReceiveInviteeNonce(ReadOnlySpan<byte> inviteeNonce)
    {
        Invitation.VerifyCommitment(_commitment, _inviteId, _vaultId, _inviteePublicKey, inviteeNonce);
        var code = Invitation.SecurityCode(_inviteId, _vaultId, _identityKey.PublicKey, _inviteePublicKey, _nonce, inviteeNonce);
        Advance(State.Responded, State.Revealed, "invitee nonce already received");
        return code;
    }

    /// <summary>After "Codes match": the grant and the verified pin, both bound to the invitee key the code covered.</summary>
    public (VaultGrant Grant, byte[] MemberPin) Complete(VaultKey vaultKey, ObjectId ownerId, AccountKey accountKey)
    {
        Advance(State.Revealed, State.Completed, "no security code to confirm");
        return (
            VaultGrant.Create(vaultKey, _vaultId, _identityKey, ownerId, _inviteeId, _inviteePublicKey),
            Pin.Create(PinKind.Verified, accountKey, _vaultId, _inviteeId, _inviteePublicKey));
    }

    private void Advance(State from, State to, string error)
    {
        lock (_gate)
        {
            _state = _state == from ? to : throw VaultCryptoException.InvalidInput(error);
        }
    }
}
