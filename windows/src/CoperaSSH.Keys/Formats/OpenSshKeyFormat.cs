using System.Security.Cryptography;
using CoperaSSH.Crypto;

namespace CoperaSSH.Keys;

/// <summary>The outer structure of an openssh-key-v1 file. <paramref name="PrivateSection"/> is still encrypted, if it was.</summary>
internal sealed record OpenSshContainer(
    OpenSshCipher Cipher, byte[] Salt, int Rounds, byte[] PublicBlob, SecretBytes PrivateSection, byte[] Tag)
{
    internal bool IsEncrypted => Cipher.Mode != OpenSshCipherMode.None;
}

internal enum OpenSshCipherMode
{
    None,
    Ctr,
    Cbc,
    Gcm,
}

internal readonly record struct OpenSshCipher(string Name, OpenSshCipherMode Mode, int KeyLength, int IvLength, int BlockSize, int TagLength)
{
    internal static OpenSshCipher None { get; } = new("none", OpenSshCipherMode.None, 0, 0, 8, 0);

    /// <summary>What <c>ssh-keygen</c> writes, and so do we.</summary>
    internal static OpenSshCipher Default { get; } = Named("aes256-ctr");

    internal static OpenSshCipher Named(string name) => name switch
    {
        "none" => None,
        "aes128-ctr" => new(name, OpenSshCipherMode.Ctr, 16, 16, 16, 0),
        "aes192-ctr" => new(name, OpenSshCipherMode.Ctr, 24, 16, 16, 0),
        "aes256-ctr" => new(name, OpenSshCipherMode.Ctr, 32, 16, 16, 0),
        "aes128-cbc" => new(name, OpenSshCipherMode.Cbc, 16, 16, 16, 0),
        "aes192-cbc" => new(name, OpenSshCipherMode.Cbc, 24, 16, 16, 0),
        "aes256-cbc" => new(name, OpenSshCipherMode.Cbc, 32, 16, 16, 0),
        "aes128-gcm@openssh.com" => new(name, OpenSshCipherMode.Gcm, 16, 12, 16, 16),
        "aes256-gcm@openssh.com" => new(name, OpenSshCipherMode.Gcm, 32, 12, 16, 16),
        _ => throw new SshKeyException(SshKeyError.UnsupportedCipher, name),
    };
}

/// <summary>
/// openssh-key-v1 (OpenSSH PROTOCOL.key): magic, cipher name, KDF name and options, key count, public key, private section
/// and, for GCM, a tag. The private section is two equal check words, the key, its comment and the padding 1, 2, 3…
/// </summary>
internal static class OpenSshKeyFormat
{
    internal const string Label = "OPENSSH PRIVATE KEY";

    private const string BcryptKdf = "bcrypt";
    private const string NoKdf = "none";
    private const int SaltLength = 16;
    private const int DefaultRounds = 16; // As ssh-keygen.
    private const int LineLength = 70;

    internal static ReadOnlySpan<byte> Magic => "openssh-key-v1\0"u8;

    internal static bool HasMagic(ReadOnlySpan<byte> blob) => blob.StartsWith(Magic);

    internal static OpenSshContainer Parse(ReadOnlySpan<byte> blob)
    {
        if (!HasMagic(blob))
        {
            throw Malformed("missing openssh-key-v1 magic");
        }

        var reader = new SshWireReader(blob[Magic.Length..]);
        var cipher = OpenSshCipher.Named(reader.Text());
        var kdf = reader.Text();
        var options = new SshWireReader(reader.String());
        byte[] salt = [];
        var rounds = 0u;
        if (kdf != (cipher.Mode == OpenSshCipherMode.None ? NoKdf : BcryptKdf))
        {
            throw new SshKeyException(SshKeyError.UnsupportedCipher, $"{cipher.Name} with KDF {kdf}");
        }

        if (kdf == BcryptKdf)
        {
            salt = options.String().ToArray();
            rounds = options.UInt32();
            if (rounds is < 1 or > BcryptPbkdf.MaxRounds)
            {
                throw new SshKeyException(SshKeyError.UnsupportedCipher, $"bcrypt rounds {rounds}");
            }
        }

        if (reader.UInt32() != 1)
        {
            throw Malformed("files with several keys are not supported");
        }

        var publicBlob = reader.String().ToArray();
        var section = reader.String();
        var tag = reader.Take(cipher.TagLength).ToArray();
        return section.IsEmpty || section.Length % cipher.BlockSize != 0
            ? throw Malformed("private section is not block aligned")
            : new OpenSshContainer(cipher, salt, (int)rounds, publicBlob, new SecretBytes(section), tag);
    }

    internal static SshPrivateKey Decrypt(OpenSshContainer container, string? passphrase)
    {
        using var plain = container.IsEncrypted ? DecryptSection(container, passphrase) : container.PrivateSection;
        var reader = new SshWireReader(plain.Span);
        if (reader.UInt32() != reader.UInt32())
        {
            throw container.IsEncrypted ? new SshKeyException(SshKeyError.WrongPassphrase) : Malformed("check bytes mismatch");
        }

        var key = SshPrivateKey.Read(ref reader);
        try
        {
            for (var index = 0; index < reader.Rest.Length; index++)
            {
                if (reader.Rest[index] != (byte)(index + 1))
                {
                    throw Malformed("bad padding");
                }
            }

            return key.PublicKeyBlob.Span.SequenceEqual(container.PublicBlob)
                ? key
                : throw new SshKeyException(SshKeyError.InvalidKey, "public key section does not match the private key");
        }
        catch (SshKeyException)
        {
            key.Dispose();
            throw;
        }
    }

    internal static string Export(SshPrivateKey key, string? passphrase, int rounds = DefaultRounds)
    {
        var cipher = string.IsNullOrEmpty(passphrase) ? OpenSshCipher.None : OpenSshCipher.Default;
        using var section = new SshWireWriter();
        var check = RandomNumberGenerator.GetBytes(sizeof(uint));
        section.Raw(check);
        section.Raw(check);
        section.String(key.Algorithm.Name());
        section.Raw(key.PrivateFields.Span);
        section.String(key.Comment);
        for (byte padding = 1; section.Length % cipher.BlockSize != 0; padding++)
        {
            section.Raw([padding]);
        }

        using var outer = new SshWireWriter();
        outer.Raw(Magic);
        outer.String(cipher.Name);
        if (cipher.Mode == OpenSshCipherMode.None)
        {
            outer.String(NoKdf);
            outer.String([]);
            outer.UInt32(1);
            outer.String(key.PublicKeyBlob.Span);
            outer.String(section.Written);
        }
        else
        {
            var salt = RandomNumberGenerator.GetBytes(SaltLength);
            using var options = new SshWireWriter();
            options.String(salt);
            options.UInt32((uint)rounds);
            using var derived = DeriveKey(cipher, passphrase, salt, rounds);
            using var encrypted = KeyCipher.AesCtr(derived.Span[..cipher.KeyLength], derived.Span[cipher.KeyLength..], section.Written);
            outer.String(BcryptKdf);
            outer.String(options.Written);
            outer.UInt32(1);
            outer.String(key.PublicKeyBlob.Span);
            outer.String(encrypted.Span);
        }

        return PemBlock.Write(Label, outer.Written, LineLength);
    }

    private static SecretBytes DecryptSection(OpenSshContainer container, string? passphrase)
    {
        var cipher = container.Cipher;
        using var derived = DeriveKey(cipher, passphrase, container.Salt, container.Rounds);
        var key = derived.Span[..cipher.KeyLength];
        var iv = derived.Span[cipher.KeyLength..];
        var data = container.PrivateSection.Span;
        return cipher.Mode switch
        {
            OpenSshCipherMode.Ctr => KeyCipher.AesCtr(key, iv, data),
            OpenSshCipherMode.Cbc => KeyCipher.CbcDecrypt(BlockCipher.Aes, key, iv, data, pkcs7: false),
            _ => KeyCipher.AesGcmOpen(key, iv, data, container.Tag),
        };
    }

    /// <summary>The cipher key, then the IV.</summary>
    private static SecretBytes DeriveKey(OpenSshCipher cipher, string? passphrase, ReadOnlySpan<byte> salt, int rounds)
    {
        using var password = KeyText.Passphrase(passphrase);
        return BcryptPbkdf.Derive(password.Span, salt, rounds, cipher.KeyLength + cipher.IvLength);
    }

    private static SshKeyException Malformed(string why) => new(SshKeyError.InvalidFormat, why);
}
