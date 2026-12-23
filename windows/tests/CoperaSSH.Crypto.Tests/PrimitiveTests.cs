using System.Security.Cryptography;
using System.Text.Json;

namespace CoperaSSH.Crypto.Tests;

public class PrimitiveTests
{
    public static TheoryData<int> Sizes => [0, 1, 2, 58, 59, 60, 61, 62, 63, 64, 65, 123, 124, 125, 188, 1000, 4091, 4092, 4093, 65_531, 65_532];

    [Theory]
    [InlineData("65A000000000000000000021")]
    [InlineData("65a00000000000000000002")]
    [InlineData("65a0000000000000000000210")]
    [InlineData("65a00000000000000000002g")]
    [InlineData("")]
    public void Object_ids_are_strict(string text) => Fixed.Fails("invalid-input", () => ObjectId.Parse(text));

    [Fact]
    public void Object_ids_round_trip()
    {
        Assert.Equal("65a000000000000000000021", ObjectId.FromBytes(Fixed.VaultId.ToByteArray()).ToString());
        Assert.StartsWith("65a00000", ObjectId.NewId(DateTimeOffset.FromUnixTimeSeconds(0x65A00000)).ToString(), StringComparison.Ordinal);
        Assert.NotEqual(ObjectId.NewId(), ObjectId.NewId());
        Assert.True(Fixed.OwnerId < Fixed.VaultId);
        Assert.Equal("\"65a000000000000000000021\"", JsonSerializer.Serialize(Fixed.VaultId));
        Assert.Equal(Fixed.VaultId, JsonSerializer.Deserialize<ObjectId>("\"65a000000000000000000021\""));
        Assert.Throws<JsonException>(() => JsonSerializer.Deserialize<ObjectId>("\"65A000000000000000000021\""));
    }

    [Theory]
    [InlineData("AAECAwQFBgcICQoLDA0ODx")] // The last character's low 4 bits must be zero.
    [InlineData("AAECAwQFBgcICQoLDA0OD")]
    [InlineData("AAECAwQFBgcICQoLDA0ODw==")]
    [InlineData("AAECAwQFBgcICQoLDA0OD+")]
    [InlineData("AAECAwQFBgcICQoLDA0ODw0")]
    [InlineData("AAECAwQFBgcICQoLDA0O w")]
    public void Item_ids_are_strict(string text) => Fixed.Fails("invalid-input", () => ItemId.Parse(text));

    [Fact]
    public void Item_ids_round_trip()
    {
        Assert.Equal(Fixed.Range(0, 16), Fixed.Item.ToByteArray());
        Assert.Equal("AAECAwQFBgcICQoLDA0ODw", Fixed.Item.ToString());
        Assert.True(Fixed.Item < Fixed.OtherItem);
        Assert.Equal(Fixed.Item, JsonSerializer.Deserialize<ItemId>(JsonSerializer.Serialize(Fixed.Item)));
        Assert.Throws<JsonException>(() => JsonSerializer.Deserialize<ItemId>("3"));
    }

    [Fact]
    public void Base64url_is_canonical()
    {
        for (var length = 0; length <= 40; length++)
        {
            var bytes = RandomNumberGenerator.GetBytes(length);
            Assert.Equal(bytes, Base64Url.Decode(Base64Url.Encode(bytes)));
        }

        Assert.All(["AB", "AA==", "A", "a+", "a/", "AA AA", "AAA\n"], text => Assert.Null(Base64Url.Decode(text)));
    }

    [Fact]
    public void Public_keys_and_scalars_are_validated()
    {
        var valid = Fixed.Owner().PublicKey;
        Assert.Equal(valid, P256PublicKey.Validate(valid));
        byte[] offCurve = [.. valid[..64], (byte)(valid[64] ^ 1)];
        byte[] compressed = [0x03, .. valid[1..]];
        byte[] unreduced = [0x04, .. Fixed.Repeated(0xFF, 64)];
        foreach (var bad in new[] { offCurve, compressed, unreduced, valid[..64], [.. valid, 0], new byte[65], [] })
        {
            Fixed.Fails("invalid-input", () => P256PublicKey.Validate(bad));
        }

        var order = Convert.FromHexString("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551");
        foreach (var bad in new[] { new byte[32], Fixed.Repeated(0xFF), order, new byte[31], new byte[33] })
        {
            Fixed.Fails("invalid-input", () => P256PrivateKey.FromScalar(bad));
        }

        order[31]--;
        Assert.True(P256PublicKey.IsValid(P256PrivateKey.FromScalar(order).PublicKey));
    }

    [Fact]
    public void Key_versions_and_codes_are_encoded_as_in_the_spec()
    {
        Assert.Equal("7fffffff", Convert.ToHexStringLower(Primitives.KeyVersionBytes(int.MaxValue)));
        Fixed.Fails("invalid-input", () => Primitives.KeyVersionBytes(0));
        Fixed.Fails("invalid-input", () => VaultKey.Generate(int.MaxValue + 1L));
        Assert.Equal("000 007", Primitives.SixDigitCode([0, 0, 0, 7]));
        Assert.Equal("967 295", Primitives.SixDigitCode([0xFF, 0xFF, 0xFF, 0xFF]));
    }

    [Fact]
    public void Protocol_constants_never_change()
    {
        Assert.Equal("termio/v1/", Protocol.LabelPrefix);
        Assert.Equal("ai.copera.ssh.keys", Protocol.KeyStoreName);
        Assert.Equal(
            [
                "invalid-input", "unsupported-format", "authentication", "checksum", "commitment", "padding", "untrusted-granter",
                "stale-key-version",
            ],
            Enum.GetValues<VaultCryptoError>().Select(error => new VaultCryptoException(error).Code));
    }

    [Fact]
    public void Secrets_are_redacted_and_zeroed()
    {
        Assert.Equal("AccountKey(redacted)", Fixed.Account().ToString());
        Assert.Equal("RecoveryKey(redacted)", new RecoveryKey(Fixed.Rk).ToString());
        Assert.Equal("VaultKey(v1, redacted)", Fixed.Vault().ToString());
        Assert.DoesNotContain("hunter2", Fixed.Plaintext("""{"kind":"host","password":"hunter2"}""").ToString(), StringComparison.Ordinal);
        byte[] source = [1, 2, 3];
        var secret = SecretBytes.Consume(source);
        Assert.Equal(new byte[3], source);
        Assert.Equal("SecretBytes(3 bytes, redacted)", secret.ToString());
        var view = secret.Span;
        secret.Dispose();
        Assert.Equal(new byte[3], view);
        Assert.Throws<ObjectDisposedException>(() => secret.Copy());
    }

    [Theory]
    [MemberData(nameof(Sizes))]
    public void Items_round_trip_around_every_padding_boundary(int size)
    {
        var content = RandomNumberGenerator.GetBytes(size);
        using var padded = ItemPadding.Pad(content);
        Assert.Equal(0, padded.Length % 64);
        Assert.InRange(padded.Length - 4 - size, 0, 63);
        Assert.Equal(content, ItemPadding.Unpad(padded.Span));
        using var key = Fixed.Vault();
        var cipher = new ItemCipher(Fixed.VaultId, key);
        var sealedItem = cipher.SealPadded(padded.Span, Fixed.Item);
        Assert.Equal(padded.Length + 29, sealedItem.Blob.Length);
        Assert.True(cipher.OpenPadded(sealedItem).ContentEquals(padded));
    }

    [Fact]
    public void Malformed_padding_is_refused()
    {
        Fixed.Fails("padding", () => ItemPadding.Pad(new byte[65_533]));
        Fixed.Fails("padding", () => ItemPadding.Unpad(new byte[65_600]));
        var padded = ItemPadding.Pad("{}"u8).Span.ToArray();
        padded[3] = 61;
        Fixed.Fails("padding", () => ItemPadding.Unpad(padded));
        padded[0] = 0xFF;
        Fixed.Fails("padding", () => ItemPadding.Unpad(padded));
    }

    [Fact]
    public void Every_flipped_byte_fails_and_nonces_are_fresh()
    {
        using var key = new SecretBytes(Fixed.Vk);
        var blob = Seal.Protect(Fixed.Mk, key, SealLabel.Item, [9]);
        Assert.NotEqual(blob, Seal.Protect(Fixed.Mk, key, SealLabel.Item, [9]));
        for (var index = 0; index < blob.Length; index++)
        {
            byte[] tampered = [.. blob];
            tampered[index] ^= 1;
            Fixed.Fails(index == 0 ? "unsupported-format" : "authentication", () => Seal.Open(tampered, key, SealLabel.Item, [9]));
        }

        Fixed.Fails("authentication", () => Seal.Open(blob, key, SealLabel.Pin, [9]));
        Fixed.Fails("authentication", () => Seal.Open(blob, key, SealLabel.Item, [8]));
        Fixed.Fails("invalid-input", () => Seal.Open(blob.AsSpan(0, 28), key, SealLabel.Item, [9]));
    }

    [Fact]
    public void Recovery_keys_round_trip_and_detect_every_single_character_typo()
    {
        const string Alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
        for (var round = 0; round < 50; round++)
        {
            using var key = RecoveryKey.Generate();
            Assert.Equal(64, key.Encoded.Length);
            Assert.Equal(key.Bytes, RecoveryKey.Parse(key.Encoded.ToLowerInvariant()).Bytes);
        }

        var encoded = new RecoveryKey(Fixed.Rk).Encoded.Replace("-", "", StringComparison.Ordinal);
        for (var index = 0; index < encoded.Length; index++)
        {
            var typo = encoded.ToCharArray();
            typo[index] = Alphabet[(Alphabet.IndexOf(typo[index], StringComparison.Ordinal) + 7) % 32];
            Fixed.Fails("checksum", () => RecoveryKey.Parse(new string(typo)));
        }

        Fixed.Fails("invalid-input", () => RecoveryKey.Parse(encoded + "0"));
        Fixed.Fails("invalid-input", () => RecoveryKey.Parse(encoded[..51] + "U"));
        Fixed.Fails("invalid-input", () => RecoveryKey.Parse(encoded[..51] + "é"));
    }
}
