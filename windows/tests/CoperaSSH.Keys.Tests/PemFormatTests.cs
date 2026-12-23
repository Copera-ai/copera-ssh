using System.Diagnostics.CodeAnalysis;
using System.Formats.Asn1;
using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Keys.Tests;

public class PemFormatTests
{
    public static TheoryData<string, int, string, PrivateKeyFormat, string> Conversions
    {
        get
        {
            var data = new TheoryData<string, int, string, PrivateKeyFormat, string>();
            foreach (var passphrase in new[] { "", Workspace.Passphrase })
            {
                data.Add("rsa", 2048, "PEM", PrivateKeyFormat.Pkcs1, passphrase);
                data.Add("ecdsa", 256, "PEM", PrivateKeyFormat.Sec1, passphrase);
                data.Add("ecdsa", 384, "PEM", PrivateKeyFormat.Sec1, passphrase);
                data.Add("ecdsa", 521, "PEM", PrivateKeyFormat.Sec1, passphrase);
                data.Add("rsa", 2048, "PKCS8", PrivateKeyFormat.Pkcs8, passphrase);
                data.Add("ecdsa", 384, "PKCS8", PrivateKeyFormat.Pkcs8, passphrase);
            }

            return data;
        }
    }

    [KeygenTheory]
    [MemberData(nameof(Conversions))]
    public void Reads_what_ssh_keygen_converts(string type, int bits, string mode, PrivateKeyFormat format, string passphrase)
    {
        using var workspace = new Workspace();
        using var original = KeyAssert.Open(workspace.NewKey(type, bits));
        workspace.RunKeygen("-q", "-p", "-N", passphrase, "-m", mode, "-f", "id");
        using var parsed = ParsedPrivateKey.Parse(workspace.ReadText("id"));
        Assert.Equal((format, passphrase.Length > 0), (parsed.Format, parsed.IsEncrypted));
        if (parsed.IsEncrypted)
        {
            KeyAssert.Fails(SshKeyError.PassphraseRequired, () => parsed.Decrypt(null));
            KeyAssert.Fails(SshKeyError.WrongPassphrase, () => parsed.Decrypt("wrong passphrase"));
        }

        using var key = parsed.Decrypt(passphrase);
        KeyAssert.SameSecret(original, key);
        Assert.Empty(key.Comment);
    }

    [LibreSslTheory]
    [InlineData(PrivateKeyFormat.Pkcs1, true, "genrsa -out plain 2048", "rsa -in plain -des3 -passout pass:pw -out key")]
    [InlineData(PrivateKeyFormat.Pkcs1, true, "genrsa -out plain 2048", "rsa -in plain -aes256 -passout pass:pw -out key")]
    [InlineData(PrivateKeyFormat.Pkcs1, false, "genrsa -out plain 2048", "rsa -in plain -outform DER -out key")]
    [InlineData(PrivateKeyFormat.Sec1, false, "ecparam -name secp384r1 -genkey -out key")]
    [InlineData(PrivateKeyFormat.Sec1, false, "ecparam -name secp521r1 -genkey -noout -outform DER -out key")]
    [InlineData(PrivateKeyFormat.Sec1, true, "ecparam -name prime256v1 -genkey -noout -out plain", "ec -in plain -aes128 -passout pass:pw -out key")]
    [InlineData(PrivateKeyFormat.Pkcs8, false, "genrsa -out plain 2048", "pkcs8 -topk8 -nocrypt -in plain -outform DER -out key")]
    [InlineData(PrivateKeyFormat.Pkcs8, true, "genrsa -out plain 2048", "pkcs8 -topk8 -v2 aes-256-cbc -in plain -passout pass:pw -out key")]
    [InlineData(
        PrivateKeyFormat.Pkcs8, true, "ecparam -name secp521r1 -genkey -noout -out plain",
        "pkcs8 -topk8 -v2 des3 -in plain -outform DER -passout pass:pw -out key")]
    public void Reads_what_openssl_writes(PrivateKeyFormat format, bool encrypted, params string[] commands)
    {
        using var workspace = new Workspace();
        foreach (var command in commands)
        {
            workspace.RunOpenSsl(command.Split(' '));
        }

        using var parsed = ParsedPrivateKey.Parse(workspace.ReadBytes("key"));
        Assert.Equal((format, encrypted), (parsed.Format, parsed.IsEncrypted));
        if (encrypted)
        {
            KeyAssert.Fails(SshKeyError.WrongPassphrase, () => parsed.Decrypt("wrong passphrase"));
        }

        using var key = parsed.Decrypt("pw");
        Assert.Equal(Workspace.WithoutComment(key.AuthorizedKeysLine), workspace.PublicKeyOf(key.ToOpenSshText()));
    }

    [Theory]
    [InlineData("SHA1")]
    [InlineData("SHA256")]
    [InlineData("SHA384")]
    [InlineData("SHA512")]
    public void Reads_what_dotnet_encrypts(string hash)
    {
        using var ecdsa = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var parameters = new PbeParameters(PbeEncryptionAlgorithm.Aes192Cbc, new HashAlgorithmName(hash), 1000);
        var der = ecdsa.ExportEncryptedPkcs8PrivateKey("pw", parameters);
        using var parsed = ParsedPrivateKey.Parse(der);
        KeyAssert.Fails(SshKeyError.WrongPassphrase, () => parsed.Decrypt("wrong"));
        using var key = parsed.Decrypt("pw");
        using var plain = ParsedPrivateKey.Parse(ecdsa.ExportPkcs8PrivateKey());
        Assert.Equal(plain.FingerprintSha256, key.FingerprintSha256);
    }

    /// <summary>The two files OpenSSL writes with `-des3`, built here so that they are tested where OpenSSL is not installed.</summary>
    [Theory]
    [InlineData(PrivateKeyFormat.Sec1)]
    [InlineData(PrivateKeyFormat.Pkcs8)]
    [SuppressMessage("Security", "CA5350", Justification = "3DES is what old key files use; only reading them is supported.")]
    [SuppressMessage("Security", "CA5351", Justification = "MD5 is the key derivation of the legacy PEM format.")]
    public void Reads_triple_des(PrivateKeyFormat format)
    {
        using var ecdsa = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var cipher = TripleDES.Create();
        byte[] file;
        if (format == PrivateKeyFormat.Sec1)
        {
            var first = MD5.HashData([.. "pw"u8, .. cipher.IV]);
            cipher.Key = [.. first, .. MD5.HashData([.. first, .. "pw"u8, .. cipher.IV]).AsSpan(0, 8)];
            var body = Convert.ToBase64String(cipher.EncryptCbc(ecdsa.ExportECPrivateKey(), cipher.IV), Base64FormattingOptions.InsertLineBreaks);
            file = Encoding.ASCII.GetBytes(
                $"-----BEGIN EC PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\nDEK-Info: DES-EDE3-CBC,{Convert.ToHexString(cipher.IV)}\n\n{body}\n-----END EC PRIVATE KEY-----\n");
        }
        else
        {
            var salt = RandomNumberGenerator.GetBytes(16);
            cipher.Key = Rfc2898DeriveBytes.Pbkdf2("pw", salt, 2048, HashAlgorithmName.SHA256, 24);
            file = Pbes2TripleDes(salt, 2048, cipher.IV, cipher.EncryptCbc(ecdsa.ExportPkcs8PrivateKey(), cipher.IV));
        }

        using var parsed = ParsedPrivateKey.Parse(file);
        Assert.Equal((format, true), (parsed.Format, parsed.IsEncrypted));
        KeyAssert.Fails(SshKeyError.WrongPassphrase, () => parsed.Decrypt("wrong"));
        using var key = parsed.Decrypt("pw");
        using var plain = ParsedPrivateKey.Parse(ecdsa.ExportPkcs8PrivateKey());
        using var expected = plain.Decrypt(null);
        KeyAssert.SameSecret(expected, key);
    }

    /// <summary>EncryptedPrivateKeyInfo (RFC 5958) with PBES2: PBKDF2 with HMAC-SHA256, then des-EDE3-CBC.</summary>
    private static byte[] Pbes2TripleDes(byte[] salt, int iterations, byte[] iv, byte[] encrypted)
    {
        var writer = new AsnWriter(AsnEncodingRules.DER);
        using (writer.PushSequence())
        {
            using (writer.PushSequence())
            {
                writer.WriteObjectIdentifier("1.2.840.113549.1.5.13");
                using (writer.PushSequence())
                {
                    using (writer.PushSequence())
                    {
                        writer.WriteObjectIdentifier("1.2.840.113549.1.5.12");
                        using (writer.PushSequence())
                        {
                            writer.WriteOctetString(salt);
                            writer.WriteInteger(iterations);
                            using (writer.PushSequence())
                            {
                                writer.WriteObjectIdentifier("1.2.840.113549.2.9");
                                writer.WriteNull();
                            }
                        }
                    }

                    using (writer.PushSequence())
                    {
                        writer.WriteObjectIdentifier("1.2.840.113549.3.7");
                        writer.WriteOctetString(iv);
                    }
                }
            }

            writer.WriteOctetString(encrypted);
        }

        return writer.Encode();
    }

    /// <summary>RFC 8410. The seed comes from a generated key: the tools at hand do not write this form.</summary>
    [Fact]
    public void Reads_an_ed25519_pkcs8_key()
    {
        using var key = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519);
        byte[] der = [.. Convert.FromHexString("302E020100300506032B657004220420"), .. key.PrivateFields.Span.Slice(4 + 32 + 4, 32)];
        using var fromPem = KeyAssert.Open(PemBlock.Write("PRIVATE KEY", der, 64));
        KeyAssert.SameSecret(key, fromPem);
        using var parsed = ParsedPrivateKey.Parse(der);
        Assert.Equal((PrivateKeyFormat.Pkcs8, key.FingerprintSha256), (parsed.Format, parsed.FingerprintSha256));
    }

    [Theory]
    [InlineData("DES-CBC,0011223344556677", SshKeyError.UnsupportedCipher)]
    [InlineData("AES-128-CBC,00112233", SshKeyError.InvalidFormat)]
    [InlineData("AES-128-CBC,zz", SshKeyError.InvalidFormat)]
    [InlineData("AES-128-CBC", SshKeyError.InvalidFormat)]
    public void Bad_legacy_headers_are_typed(string dekInfo, SshKeyError error) => KeyAssert.Fails(error, () => ParsedPrivateKey.Parse(
        $"-----BEGIN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\nDEK-Info: {dekInfo}\n\nAAAA\n-----END RSA PRIVATE KEY-----\n"));

    [Fact]
    public void A_curve_that_is_not_nist_is_refused()
    {
        // ECPrivateKey with the OID of secp256k1.
        byte[] der = [.. Convert.FromHexString("302E0201010420"), .. Enumerable.Repeat((byte)1, 32), .. Convert.FromHexString("A00706052B8104000A")];
        KeyAssert.Fails(SshKeyError.UnsupportedAlgorithm, () => ParsedPrivateKey.Parse(der));
    }
}
