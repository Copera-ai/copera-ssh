using System.Buffers.Binary;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Crypto;

/// <summary>HKDF, hash and comparison conventions of docs/E2E.md §2 and §3.</summary>
internal static class Primitives
{
    /// <summary>HKDF info names of §3.1. Protocol constants: never renamed.</summary>
    internal static class Derivation
    {
        internal const string RecoveryKek = "recovery-kek";
        internal const string Wrap = "wrap";
        internal const string OwnerProof = "owner-proof";
        internal const string Item = "item";
        internal const string DeviceGrant = "device-grant";
        internal const string VaultGrant = "vault-grant";
    }

    /// <summary>Hash domains of §3.3. Protocol constants: never renamed.</summary>
    internal static class HashDomain
    {
        internal const string RecoveryCheck = "recovery-check";
        internal const string PairCommit = "pair-commit";
        internal const string Sas = "sas";
        internal const string InviteCommit = "invite-commit";
        internal const string MemberCode = "member-code";
    }

    /// <summary><c>L(name) = UTF8("termio/v1/" + name)</c>.</summary>
    internal static byte[] Label(string name) => Encoding.UTF8.GetBytes(Protocol.LabelPrefix + name);

    /// <summary><c>HKDF-SHA256(ikm, info = L(name), salt)</c>, 32 bytes. An empty salt is the zero-length string.</summary>
    internal static SecretBytes Hkdf(SecretBytes ikm, string name, ReadOnlySpan<byte> salt = default)
    {
        // A copy: the owner may be signing out and disposing the key on another thread.
        using var key = ikm.Copy();
        Span<byte> derived = stackalloc byte[Protocol.KeySize];
        HKDF.DeriveKey(HashAlgorithmName.SHA256, key.Span, derived, salt, Label(name));
        return SecretBytes.Consume(derived);
    }

    /// <summary><c>SHA-256(L(domain) ‖ parts…)</c>.</summary>
    internal static byte[] Hash(string domain, params ReadOnlySpan<byte[]> parts)
    {
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        hash.AppendData(Label(domain));
        foreach (var part in parts)
        {
            hash.AppendData(part);
        }

        return hash.GetHashAndReset();
    }

    internal static ReadOnlySpan<byte> ExpectLength(ReadOnlySpan<byte> bytes, int length, string what) =>
        bytes.Length == length
            ? bytes
            : throw VaultCryptoException.InvalidInput($"{what} must be {length} bytes, got {bytes.Length}");

    internal static long ExpectKeyVersion(long keyVersion) =>
        keyVersion is >= Protocol.MinKeyVersion and <= Protocol.MaxKeyVersion
            ? keyVersion
            : throw VaultCryptoException.InvalidInput("keyVersion out of range");

    /// <summary><c>u32be(n)</c> of a valid <c>keyVersion</c>.</summary>
    internal static byte[] KeyVersionBytes(long keyVersion)
    {
        var bytes = new byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(bytes, (uint)ExpectKeyVersion(keyVersion));
        return bytes;
    }

    /// <summary><c>u32be(digest[0..4]) mod 10⁶</c>, zero-padded, as <c>"482 913"</c> (SAS and security code).</summary>
    internal static string SixDigitCode(ReadOnlySpan<byte> digest)
    {
        var value = BinaryPrimitives.ReadUInt32BigEndian(digest) % 1_000_000;
        return value.ToString("000 000", CultureInfo.InvariantCulture);
    }
}
