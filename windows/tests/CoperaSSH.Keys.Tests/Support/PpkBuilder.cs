using System.Diagnostics.CodeAnalysis;
using System.Security.Cryptography;
using System.Text;
using Org.BouncyCastle.Crypto.Generators;
using Org.BouncyCastle.Crypto.Parameters;

namespace CoperaSSH.Keys.Tests;

/// <summary>
/// Writes PuTTY files, from the PuTTY manual (appendix C) and with none of the code under test but the wire writer. The
/// app itself never writes this format.
/// </summary>
internal sealed record PpkBuilder(int Version, string Passphrase = "")
{
    internal string Flavour { get; init; } = "Argon2id";

    internal int Lanes { get; init; } = 1;

    /// <summary>Fills the last cipher block; random when not set, as PuTTY does.</summary>
    internal byte? Padding { get; init; }

    [SuppressMessage("Security", "CA5350", Justification = "What PuTTY version 2 files use.")]
    internal string Build(SshPrivateKey key)
    {
        var encrypted = Passphrase.Length > 0;
        var encryption = encrypted ? "aes256-cbc" : "none";
        var plain = PrivateBlob(key);
        if (encrypted)
        {
            var padding = RandomNumberGenerator.GetBytes((16 - (plain.Length % 16)) % 16);
            plain = [.. plain, .. Padding is { } fill ? padding.Select(_ => fill) : padding];
        }

        var password = Encoding.UTF8.GetBytes(Passphrase);
        var salt = Enumerable.Range(0, 16).Select(value => (byte)value).ToArray();
        byte[] cipherKey, iv, macKey;
        if (Version == 2)
        {
            cipherKey = [.. SHA1.HashData([0, 0, 0, 0, .. password]), .. SHA1.HashData([0, 0, 0, 1, .. password]).Take(12)];
            iv = new byte[16];
            macKey = SHA1.HashData([.. "putty-private-key-file-mac-key"u8, .. password]);
        }
        else
        {
            var derived = encrypted ? Argon2(password, salt) : [];
            (cipherKey, iv, macKey) = ([.. derived.Take(32)], [.. derived.Skip(32).Take(16)], [.. derived.Skip(48)]);
        }

        using var macInput = new SshWireWriter();
        macInput.String(key.Algorithm.Name());
        macInput.String(encryption);
        macInput.String(key.Comment);
        macInput.String(key.PublicKeyBlob.Span);
        macInput.String(plain);
        var mac = Version == 2 ? HMACSHA1.HashData(macKey, macInput.Written) : HMACSHA256.HashData(macKey, macInput.Written);

        using var aes = Aes.Create();
        if (encrypted)
        {
            aes.Key = cipherKey;
            plain = aes.EncryptCbc(plain, iv, PaddingMode.None);
        }

        var derivation = Version == 3 && encrypted
            ? $"Key-Derivation: {Flavour}\nArgon2-Memory: 64\nArgon2-Passes: 2\nArgon2-Parallelism: {Lanes}\n"
                + $"Argon2-Salt: {Convert.ToHexStringLower(salt)}\n"
            : "";
        return $"PuTTY-User-Key-File-{Version}: {key.Algorithm.Name()}\nEncryption: {encryption}\nComment: {key.Comment}\n"
            + Lines("Public", key.PublicKeyBlob.ToArray()) + derivation + Lines("Private", plain)
            + $"Private-MAC: {Convert.ToHexStringLower(mac)}\n";
    }

    private static string Lines(string name, byte[] blob)
    {
        var lines = Convert.ToBase64String(blob).Chunk(64).Select(line => new string(line)).ToList();
        return $"{name}-Lines: {lines.Count}\n{string.Join('\n', lines)}\n";
    }

    /// <summary>RSA: d, p, q, q⁻¹. ECDSA: the scalar. Ed25519: the seed as a string.</summary>
    private static byte[] PrivateBlob(SshPrivateKey key)
    {
        var fields = new SshWireReader(key.PrivateFields.Span);
        using var blob = new SshWireWriter();
        switch (key.Algorithm)
        {
            case SshKeyAlgorithm.Rsa:
                fields.MPInt();
                fields.MPInt();
                var d = fields.MPInt();
                var inverseQ = fields.MPInt();
                blob.MPInt(d);
                blob.MPInt(fields.MPInt());
                blob.MPInt(fields.MPInt());
                blob.MPInt(inverseQ);
                break;
            case SshKeyAlgorithm.Ed25519:
                fields.String();
                blob.String(fields.String()[..32]);
                break;
            default:
                fields.String();
                fields.String();
                blob.MPInt(fields.MPInt());
                break;
        }

        return blob.ToArray();
    }

    private byte[] Argon2(byte[] password, byte[] salt)
    {
        var generator = new Argon2BytesGenerator();
        generator.Init(new Argon2Parameters.Builder(Flavour switch
        {
            "Argon2d" => 0,
            "Argon2i" => 1,
            _ => 2, // The type numbers of RFC 9106.
        }).WithVersion(0x13).WithMemoryAsKB(64).WithIterations(2).WithParallelism(Lanes).WithSalt(salt).Build());
        var output = new byte[80];
        generator.GenerateBytes(password, output);
        return output;
    }
}
