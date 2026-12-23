using System.Security.Cryptography;

namespace CoperaSSH.Crypto;

/// <summary>Commit-then-reveal device pairing (docs/E2E.md §5.3).</summary>
public static class Pairing
{
    /// <summary><c>SHA-256(L("pair-commit") ‖ devicePub ‖ nD)</c>.</summary>
    public static byte[] Commitment(ReadOnlySpan<byte> devicePublicKey, ReadOnlySpan<byte> nonce) => Primitives.Hash(
        Primitives.HashDomain.PairCommit, P256PublicKey.Validate(devicePublicKey), ProtocolNonce(nonce));

    /// <summary><c>commitment</c> on mismatch (constant-time).</summary>
    public static void VerifyCommitment(ReadOnlySpan<byte> commitment, ReadOnlySpan<byte> devicePublicKey, ReadOnlySpan<byte> nonce)
    {
        if (!CryptographicOperations.FixedTimeEquals(Commitment(devicePublicKey, nonce), commitment))
        {
            throw new VaultCryptoException(VaultCryptoError.Commitment);
        }
    }

    /// <summary>
    /// The code both screens show, as <c>"482 913"</c>:
    /// <c>u32be(SHA-256(L("sas") ‖ requestId ‖ devicePub ‖ E_pub ‖ nD)[0..4]) mod 10⁶</c>.
    /// </summary>
    public static string Sas(
        ObjectId requestId, ReadOnlySpan<byte> devicePublicKey, ReadOnlySpan<byte> approverPublicKey, ReadOnlySpan<byte> nonce) =>
        Primitives.SixDigitCode(SasDigest(requestId, devicePublicKey, approverPublicKey, nonce));

    internal static byte[] SasDigest(
        ObjectId requestId, ReadOnlySpan<byte> devicePublicKey, ReadOnlySpan<byte> approverPublicKey, ReadOnlySpan<byte> nonce) =>
        Primitives.Hash(
            Primitives.HashDomain.Sas, requestId.ToByteArray(), P256PublicKey.Validate(devicePublicKey),
            P256PublicKey.Validate(approverPublicKey), ProtocolNonce(nonce));

    private static byte[] ProtocolNonce(ReadOnlySpan<byte> nonce) =>
        Primitives.ExpectLength(nonce, Protocol.ProtocolNonceSize, "pairing nonce").ToArray();
}

/// <summary>
/// The new device D (§5.3). One instance is one request: it keeps <c>nD</c> and, after the respond step, the approver's
/// <c>E_pub</c> in memory, and never takes either from the server again.
/// </summary>
public sealed class PairingRequester
{
    private readonly IDeviceKey _deviceKey;
    private readonly byte[] _nonce;
    private readonly byte[] _commitment;
    private readonly Lock _gate = new();
    private byte[]? _approverPublicKey;
    private bool _finished;

    /// <summary>The device key stays the caller's.</summary>
    public PairingRequester(IDeviceKey deviceKey)
        : this(deviceKey, RandomNumberGenerator.GetBytes(Protocol.ProtocolNonceSize))
    {
    }

    internal PairingRequester(IDeviceKey deviceKey, byte[] nonce)
    {
        ArgumentNullException.ThrowIfNull(deviceKey);
        _deviceKey = deviceKey;
        _nonce = nonce;
        DevicePublicKey = deviceKey.PublicKey;
        _commitment = Pairing.Commitment(DevicePublicKey, nonce);
    }

    public byte[] DevicePublicKey { get; }

    /// <summary><c>commitment</c> for <c>POST /keys/pairing</c>.</summary>
    public byte[] Commitment => [.. _commitment];

    /// <summary>
    /// Step 3, after the server shows the approver's <c>E_pub</c>: keeps it and returns the nonce to reveal plus the code to
    /// show. Accepts exactly one response; a retry needs a new requester (a new <c>nD</c>).
    /// </summary>
    public (byte[] Reveal, string Sas) ReceiveResponse(ObjectId requestId, ReadOnlySpan<byte> approverPublicKey)
    {
        var approver = P256PublicKey.Validate(approverPublicKey);
        var sas = Pairing.Sas(requestId, DevicePublicKey, approver, _nonce);
        lock (_gate)
        {
            if (_approverPublicKey is not null)
            {
                throw VaultCryptoException.InvalidInput("pairing response already received");
            }

            _approverPublicKey = approver;
        }

        return ([.. _nonce], sas);
    }

    /// <summary>
    /// Step 5: opens the approved grant with the <c>E_pub</c> kept at step 3, which the server's copy must equal (else
    /// <c>authentication</c>). Run <see cref="AccountKey.Verify"/> on the result.
    /// </summary>
    public AccountKey OpenGrant(DeviceGrant grant, ObjectId deviceId)
    {
        ArgumentNullException.ThrowIfNull(grant);
        lock (_gate)
        {
            if (_approverPublicKey is null || _finished)
            {
                throw VaultCryptoException.InvalidInput("pairing not revealed");
            }

            if (!CryptographicOperations.FixedTimeEquals(grant.ApproverPublicKey, _approverPublicKey))
            {
                throw new VaultCryptoException(VaultCryptoError.Authentication);
            }

            var accountKey = DeviceGrant.Open(grant.Wrap, _approverPublicKey, _deviceKey, deviceId);
            _finished = true;
            return accountKey;
        }
    }
}

/// <summary>
/// The existing device A that holds the MK (§5.3). One instance per request: it snapshots the request (device key,
/// commitment) when first seen and creates <c>E</c> once.
/// </summary>
public sealed class PairingApprover : IDisposable
{
    private enum State
    {
        Responded,
        Revealed,
        Finished,
    }

    private readonly ObjectId _requestId;
    private readonly ObjectId _deviceId;
    private readonly byte[] _devicePublicKey;
    private readonly byte[] _commitment;
    private readonly P256PrivateKey _ephemeral;
    private readonly Lock _gate = new();
    private State _state = State.Responded;

    /// <summary>From the pairing request as first received. Fails on a malformed key or commitment.</summary>
    public PairingApprover(ObjectId requestId, ObjectId deviceId, ReadOnlySpan<byte> devicePublicKey, ReadOnlySpan<byte> commitment)
        : this(requestId, deviceId, devicePublicKey, commitment, P256PrivateKey.Generate())
    {
    }

    internal PairingApprover(
        ObjectId requestId, ObjectId deviceId, ReadOnlySpan<byte> devicePublicKey, ReadOnlySpan<byte> commitment, P256PrivateKey ephemeral)
    {
        _requestId = requestId;
        _deviceId = deviceId;
        _devicePublicKey = P256PublicKey.Validate(devicePublicKey);
        _commitment = Primitives.ExpectLength(commitment, Protocol.HashSize, "commitment").ToArray();
        _ephemeral = ephemeral;
        ApproverPublicKey = ephemeral.PublicKey;
    }

    /// <summary><c>approverPublicKey</c> for <c>POST /keys/pairing/:id/respond</c>.</summary>
    public byte[] ApproverPublicKey { get; }

    /// <summary>
    /// Steps 3–4: verifies the revealed <c>nD</c> against the commitment kept locally (<c>commitment</c>: abort) and returns
    /// the code. Only one reveal is accepted.
    /// </summary>
    public string ReceiveReveal(ReadOnlySpan<byte> nonce)
    {
        Pairing.VerifyCommitment(_commitment, _devicePublicKey, nonce);
        var sas = Pairing.Sas(_requestId, _devicePublicKey, ApproverPublicKey, nonce);
        Advance(State.Responded, State.Revealed, "pairing reveal already received");
        return sas;
    }

    /// <summary>
    /// Step 5, after the user compared the code: grants the MK with the same <c>E</c>. The re-fetched request must match what
    /// the code covered (else <c>commitment</c>). Single use.
    /// </summary>
    public DeviceGrant Approve(AccountKey accountKey, ReadOnlySpan<byte> refetchedDevicePublicKey, ReadOnlySpan<byte> refetchedCommitment) =>
        Approve(accountKey, refetchedDevicePublicKey, refetchedCommitment, testNonce: null);

    internal DeviceGrant Approve(
        AccountKey accountKey, ReadOnlySpan<byte> refetchedDevicePublicKey, ReadOnlySpan<byte> refetchedCommitment, byte[]? testNonce)
    {
        if (!CryptographicOperations.FixedTimeEquals(refetchedDevicePublicKey, _devicePublicKey)
            || !CryptographicOperations.FixedTimeEquals(refetchedCommitment, _commitment))
        {
            throw new VaultCryptoException(VaultCryptoError.Commitment);
        }

        Advance(State.Revealed, State.Finished, "pairing not revealed or already approved");
        return DeviceGrant.Create(accountKey, _deviceId, _devicePublicKey, _ephemeral, testNonce);
    }

    public void Dispose() => _ephemeral.Dispose();

    private void Advance(State from, State to, string error)
    {
        lock (_gate)
        {
            _state = _state == from ? to : throw VaultCryptoException.InvalidInput(error);
        }
    }
}
