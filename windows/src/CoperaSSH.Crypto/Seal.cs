using System.Security.Cryptography;

namespace CoperaSSH.Crypto;

/// <summary>What a sealed value is for. The label is bound into the AAD (docs/E2E.md §3.2).</summary>
internal enum SealLabel
{
    MkRecovery,
    DeviceGrant,
    IdentityPrivate,
    VaultGrant,
    Pin,

    /// <summary>
    /// Trust-on-first-use pin (§7.6): the same blob as <see cref="Pin"/> under another label, so a server cannot present an
    /// unverified pin as a verified one.
    /// </summary>
    PinTofu,
    Item,
}

/// <summary>
/// <c>seal(key, label, context, plaintext) = 0x01 ‖ nonce(12) ‖ ciphertext ‖ tag(16)</c>, AES-256-GCM with
/// <c>AAD = L(label) ‖ context</c> (docs/E2E.md §2).
/// </summary>
internal static class Seal
{
    internal const byte Format = 0x01;

    /// <summary>Bytes added to every plaintext (29).</summary>
    internal const int Overhead = 1 + Protocol.GcmNonceSize + Protocol.TagSize;

    /// <summary>The name in the spec. Protocol constants: never renamed.</summary>
    internal static string NameOf(SealLabel label) => label switch
    {
        SealLabel.MkRecovery => "mk-recovery",
        SealLabel.DeviceGrant => "device-grant",
        SealLabel.IdentityPrivate => "identity-private",
        SealLabel.VaultGrant => "vault-grant",
        SealLabel.Pin => "pin",
        SealLabel.PinTofu => "pin-tofu",
        SealLabel.Item => "item",
        _ => throw new ArgumentOutOfRangeException(nameof(label)),
    };

    /// <summary>
    /// Seals with a fresh random nonce. Production code never passes <paramref name="testNonce"/>: it exists to reproduce the
    /// vectors, and reusing a nonce with a key breaks AES-GCM.
    /// </summary>
    internal static byte[] Protect(
        ReadOnlySpan<byte> plaintext, SecretBytes key, SealLabel label, ReadOnlySpan<byte> context, byte[]? testNonce = null)
    {
        var blob = new byte[Overhead + plaintext.Length];
        blob[0] = Format;
        var nonce = blob.AsSpan(1, Protocol.GcmNonceSize);
        if (testNonce is null)
        {
            RandomNumberGenerator.Fill(nonce);
        }
        else
        {
            Primitives.ExpectLength(testNonce, Protocol.GcmNonceSize, "nonce").CopyTo(nonce);
        }

        using var gcm = CreateGcm(key);
        gcm.Encrypt(nonce, plaintext, blob.AsSpan(1 + nonce.Length, plaintext.Length), blob.AsSpan(blob.Length - Protocol.TagSize), Aad(label, context));
        return blob;
    }

    /// <summary>Seals a key. A copy is sealed, so a concurrent dispose of <paramref name="plaintext"/> cannot seal zeros.</summary>
    internal static byte[] Protect(
        SecretBytes plaintext, SecretBytes key, SealLabel label, ReadOnlySpan<byte> context, byte[]? testNonce = null)
    {
        using var copy = plaintext.Copy();
        return Protect(copy.Span, key, label, context, testNonce);
    }

    /// <summary>Fails with <c>invalid-input</c> (shorter than 29 bytes), <c>unsupported-format</c> or <c>authentication</c>.</summary>
    internal static SecretBytes Open(ReadOnlySpan<byte> blob, SecretBytes key, SealLabel label, ReadOnlySpan<byte> context)
    {
        if (blob.Length < Overhead)
        {
            throw VaultCryptoException.InvalidInput("sealed blob too short");
        }

        if (blob[0] != Format)
        {
            throw new VaultCryptoException(VaultCryptoError.UnsupportedFormat);
        }

        var plaintext = new byte[blob.Length - Overhead];
        using var gcm = CreateGcm(key);
        try
        {
            gcm.Decrypt(
                blob.Slice(1, Protocol.GcmNonceSize), blob.Slice(1 + Protocol.GcmNonceSize, plaintext.Length), blob[^Protocol.TagSize..],
                plaintext, Aad(label, context));
        }
        catch (AuthenticationTagMismatchException exception)
        {
            throw new VaultCryptoException(VaultCryptoError.Authentication, innerException: exception);
        }

        return SecretBytes.Consume(plaintext);
    }

    private static AesGcm CreateGcm(SecretBytes key)
    {
        using var copy = key.Copy();
        return new AesGcm(Primitives.ExpectLength(copy.Span, Protocol.KeySize, "seal key"), Protocol.TagSize);
    }

    private static byte[] Aad(SealLabel label, ReadOnlySpan<byte> context) => [.. Primitives.Label(NameOf(label)), .. context];
}
