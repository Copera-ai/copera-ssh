using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Keys.Tests;

public class PrimitiveTests
{
    // Eric Young's vectors, distributed with the reference implementation of Blowfish.
    [Theory]
    [InlineData("0000000000000000", 0x00000000, 0x00000000, 0x4EF99745, 0x6198DD78)]
    [InlineData("FFFFFFFFFFFFFFFF", 0xFFFFFFFF, 0xFFFFFFFF, 0x51866FD5, 0xB85ECB8A)]
    [InlineData("3000000000000000", 0x10000000, 0x00000001, 0x7D856F9A, 0x613063F2)]
    [InlineData("0123456789ABCDEF", 0x11111111, 0x11111111, 0x61F9C380, 0x2281B096)]
    public void Blowfish_known_answers(string key, uint left, uint right, uint expectedLeft, uint expectedRight)
    {
        using var cipher = new Blowfish();
        cipher.Expand(Convert.FromHexString(key));
        cipher.Encrypt(ref left, ref right);
        Assert.Equal((expectedLeft, expectedRight), (left, right));
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-1)]
    [InlineData(BcryptPbkdf.MaxRounds + 1)]
    public void Bcrypt_refuses_hostile_rounds(int rounds) =>
        KeyAssert.Fails(SshKeyError.UnsupportedCipher, () => BcryptPbkdf.Derive("p"u8, "salt"u8, rounds, 48));

    /// <summary>NIST SP 800-38A F.5.5, and a counter that wraps around all 128 bits.</summary>
    [Fact]
    public void Aes_ctr_known_answer_and_wrap()
    {
        var key = Convert.FromHexString("603DEB1015CA71BE2B73AEF0857D77811F352C073B6108D72D9810A30914DFF4");
        using var output = KeyCipher.AesCtr(
            key, Convert.FromHexString("F0F1F2F3F4F5F6F7F8F9FAFBFCFDFEFF"),
            Convert.FromHexString("6BC1BEE22E409F96E93D7E117393172AAE2D8A571E03AC9C9EB76FAC45AF8E51"));
        Assert.Equal("601EC313775789A5B7A7F504BBF3D228F443E3CA4D62B59ACA84E990CACAF5C5", Convert.ToHexString(output.Span));

        var last = Enumerable.Repeat((byte)0xFF, 16).ToArray();
        using var wrapped = KeyCipher.AesCtr(key, last, new byte[20]);
        using var aes = Aes.Create();
        aes.Key = key;
        byte[] expected = [.. aes.EncryptEcb(last, PaddingMode.None), .. aes.EncryptEcb(new byte[16], PaddingMode.None)[..4]];
        Assert.Equal(expected, wrapped.Span.ToArray());
    }

    [Theory]
    [InlineData("SHA256")]
    [InlineData(null)]
    public void Pbkdf2_matches_its_definition(string? hash)
    {
        // The first block is U1 xor U2, with U1 = HMAC(password, salt ‖ 1). SHA-224 comes from another library.
        using var password = KeyText.Passphrase("password");
        using var key = KeyCipher.Pbkdf2(password, "salt"u8, 2, hash is null ? null : new HashAlgorithmName(hash), 24);
        Func<byte[], byte[]> hmac = data => HMACSHA256.HashData("password"u8, data);
        if (hash is null)
        {
            var mac = new Org.BouncyCastle.Crypto.Macs.HMac(new Org.BouncyCastle.Crypto.Digests.Sha224Digest());
            mac.Init(new Org.BouncyCastle.Crypto.Parameters.KeyParameter(Encoding.UTF8.GetBytes("password")));
            hmac = data =>
            {
                var output = new byte[mac.GetMacSize()];
                mac.BlockUpdate(data, 0, data.Length);
                mac.DoFinal(output, 0);
                return output;
            };
        }

        var first = hmac([.. "salt"u8, 0, 0, 0, 1]);
        var second = hmac(first);
        Assert.Equal(first.Zip(second, (a, b) => (byte)(a ^ b)).Take(24), key.Span.ToArray());
        KeyAssert.Fails(SshKeyError.UnsupportedCipher, () => KeyCipher.Pbkdf2(password, "salt"u8, 0, null, 24));
    }

    [Fact]
    public void Wire_numbers_are_minimal_and_reads_are_bounded()
    {
        using var writer = new SshWireWriter();
        writer.MPInt([0, 0, 0x80, 1]);
        writer.MPInt([0]);
        Assert.Equal("00000003008001" + "00000000", Convert.ToHexString(writer.Written));
        var reader = new SshWireReader(writer.Written);
        Assert.Equal([0x80, 1], reader.MPInt().ToArray());
        Assert.True(reader.MPInt().IsEmpty && reader.Rest.IsEmpty);
        KeyAssert.Fails(SshKeyError.InvalidFormat, () => new SshWireReader([0xFF, 0xFF, 0xFF, 0xFF, 1]).String());
        KeyAssert.Fails(SshKeyError.InvalidFormat, () => new SshWireReader([0, 0, 0, 1, 0x80]).MPInt());
        KeyAssert.Fails(SshKeyError.InvalidFormat, () => new SshWireReader([0, 0, 0, 1, 0xFF]).Text());
    }

    [Theory]
    [InlineData(SshKeyAlgorithm.EcdsaP256, 32)]
    [InlineData(SshKeyAlgorithm.EcdsaP384, 48)]
    [InlineData(SshKeyAlgorithm.EcdsaP521, 66)]
    public void An_ecdsa_scalar_out_of_range_is_refused(SshKeyAlgorithm algorithm, int size)
    {
        foreach (var scalar in new[] { [], new byte[size], [.. Enumerable.Repeat((byte)0xFF, size)], [1, .. new byte[size]] })
        {
            KeyAssert.Fails(SshKeyError.InvalidKey, () => SshPrivateKey.FromEcdsa(algorithm, scalar, default, ""));
        }
    }

    [Fact]
    public void The_order_of_the_curve_is_the_first_scalar_refused()
    {
        var scalar = Convert.FromHexString("FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551");
        KeyAssert.Fails(SshKeyError.InvalidKey, () => SshPrivateKey.FromEcdsa(SshKeyAlgorithm.EcdsaP256, scalar, default, ""));
        scalar[^1]--;
        using var key = SshPrivateKey.FromEcdsa(SshKeyAlgorithm.EcdsaP256, scalar, default, "");
        Assert.Equal(SshKeyAlgorithm.EcdsaP256, key.Algorithm);
    }

    [Fact]
    public void An_inconsistent_rsa_key_is_refused()
    {
        using var rsa = RSA.Create(2048);
        var key = rsa.ExportParameters(true);
        KeyAssert.Fails(
            SshKeyError.InvalidKey, "do not match the modulus",
            () => SshPrivateKey.FromRsa(key.Modulus, key.Exponent, key.D, key.InverseQ, key.P, key.P, ""));
        KeyAssert.Fails(
            SshKeyError.InvalidKey, "1024 to 16384 bits",
            () => SshPrivateKey.FromRsa(key.P.AsSpan(1), key.Exponent, key.D, key.InverseQ, key.P, key.Q, ""));
        KeyAssert.Fails(
            SshKeyError.InvalidKey, "exponent", () => SshPrivateKey.FromRsa(key.Modulus, key.Modulus, key.D, key.InverseQ, key.P, key.Q, ""));
    }
}
