using System.Security.Cryptography;
using System.Text;
using CoperaSSH.Api;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Platform.Windows.Tests;

/// <summary>The files, on any system, with a protector that stands in for DPAPI.</summary>
public sealed class SecretStoreTests : IDisposable
{
    private readonly string _directory = Directory.CreateTempSubdirectory("copera-ssh-tests-").FullName;
    private readonly SecretFolder _folder;

    public SecretStoreTests() => _folder = new SecretFolder(_directory, new FakeProtector());

    public void Dispose() => Directory.Delete(_directory, recursive: true);

    [Fact]
    public void Tokens_are_kept_replaced_and_cleared()
    {
        var store = new ProtectedTokenStore(_folder);
        Assert.Null(store.Load());
        var tokens = new AuthTokens("fixture-access", "fixture-refresh", DateTimeOffset.UnixEpoch);
        store.Save(tokens);
        store.Save(tokens with { AccessToken = "fixture-newer" });
        Assert.Equal("fixture-newer", new ProtectedTokenStore(_folder).Load()!.AccessToken);
        Assert.Single(Directory.GetFiles(_directory)); // No temporary file is left.
        store.Clear();
        store.Clear();
        Assert.Null(store.Load());
    }

    [Fact]
    public void Tokens_that_do_not_open_mean_signing_in_again()
    {
        var store = new ProtectedTokenStore(_folder);
        store.Save(new AuthTokens("fixture-access", "fixture-refresh", DateTimeOffset.UnixEpoch));
        Damage();
        Assert.Null(store.Load());
    }

    [Fact]
    public void The_account_key_comes_back_with_its_owner()
    {
        var store = new ProtectedKeyStore(_folder);
        Assert.Null(store.LoadAccountKey());
        using var key = AccountKey.Generate();
        var (userId, deviceId) = (ObjectId.NewId(), ObjectId.NewId());
        store.SaveAccountKey(new StoredAccountKey(userId, deviceId, key));
        var loaded = store.LoadAccountKey()!;
        using var again = loaded.AccountKey;
        Assert.Equal((userId, deviceId, key.OwnerProofHeader), (loaded.UserId, loaded.DeviceId, again.OwnerProofHeader));
        store.DeleteAll();
        Assert.Null(store.LoadAccountKey());
        Assert.Empty(Directory.GetFiles(_directory));
    }

    [Fact]
    public void A_software_device_key_comes_back()
    {
        var store = new ProtectedKeyStore(_folder);
        Assert.Null(store.LoadDeviceKey());
        using var key = SoftwareDeviceKey.Generate();
        store.SaveDeviceKey(key);
        using var loaded = store.LoadDeviceKey();
        Assert.Equal(key.PublicKey, loaded!.PublicKey);
    }

    [Fact]
    public void A_damaged_key_is_an_error_and_stays_where_it_is()
    {
        var store = new ProtectedKeyStore(_folder);
        using var key = AccountKey.Generate();
        store.SaveAccountKey(new StoredAccountKey(ObjectId.NewId(), ObjectId.NewId(), key));
        Damage();
        Assert.Throws<SecretStoreException>(store.LoadAccountKey);
        Assert.Single(Directory.GetFiles(_directory));
        store.DeleteAll();
        Assert.Null(store.LoadAccountKey());
    }

    [Fact]
    public void One_secret_cannot_take_the_place_of_another()
    {
        var local = new ProtectedLocalVaultKeyStore(_folder);
        using var secret = SecretBytes.Random(32);
        local.SaveKey(secret);
        using (var loaded = local.LoadKey())
        {
            Assert.True(secret.ContentEquals(loaded!));
        }

        File.Copy(Path.Combine(_directory, "local-vault-key.bin"), Path.Combine(_directory, "device-key.bin"));
        Assert.Throws<SecretStoreException>(new ProtectedKeyStore(_folder).LoadDeviceKey);
        local.DeleteKey();
        Assert.Null(local.LoadKey());
    }

    [Fact]
    public void A_local_vault_key_that_does_not_open_is_reported_as_the_vaults_error()
    {
        var store = new ProtectedLocalVaultKeyStore(_folder);
        using var secret = SecretBytes.Random(32);
        store.SaveKey(secret);
        Damage();
        Assert.Equal(LocalVaultError.KeyMismatch, Assert.Throws<LocalVaultException>(store.LoadKey).Error);
        Assert.Single(Directory.GetFiles(_directory));
    }

    /// <summary>What a TPM key does, with a key of this system in its place.</summary>
    [Fact]
    public void Both_ways_to_derive_agree_with_the_other_side()
    {
        using var key = ECDiffieHellman.Create(ECCurve.NamedCurves.nistP256);
        var point = key.ExportParameters(includePrivateParameters: false).Q;
        byte[] publicKey = [0x04, .. point.X!, .. point.Y!];
        using var peer = SoftwareDeviceKey.Generate();
        byte[] salt = [.. peer.PublicKey, .. publicKey];
        using var expected = peer.DeriveKey(publicKey, salt, "info"u8);
        foreach (var derivation in Enum.GetValues<KeyDerivation>())
        {
            using var derived = DeviceKeyAgreement.Derive(key, derivation, peer.PublicKey, salt, "info"u8);
            Assert.True(expected.ContentEquals(derived), derivation.ToString());
        }
    }

    [Fact]
    public void A_write_that_fails_keeps_the_previous_value()
    {
        var protector = new FakeProtector();
        var folder = new SecretFolder(_directory, protector);
        folder.Write("secret", [1]);
        protector.Fails = true;
        Assert.Throws<SecretStoreException>(() => folder.Write("secret", [2]));
        protector.Fails = false;
        using var kept = folder.Read("secret");
        Assert.Equal([1], kept!.Span.ToArray());
        Assert.Single(Directory.GetFiles(_directory));
    }

    private void Damage()
    {
        var path = Directory.GetFiles(_directory).Single();
        var bytes = File.ReadAllBytes(path);
        bytes[^1] ^= 1;
        File.WriteAllBytes(path, bytes);
    }

    /// <summary>AES-GCM with a key of this run and the purpose as associated data.</summary>
    private sealed class FakeProtector : ISecretProtector
    {
        private static readonly byte[] Key = RandomNumberGenerator.GetBytes(32);

        internal bool Fails { get; set; }

        public byte[] Protect(ReadOnlySpan<byte> secret, string purpose)
        {
            if (Fails)
            {
                throw new CryptographicException();
            }

            var box = new byte[28 + secret.Length];
            RandomNumberGenerator.Fill(box.AsSpan(0, 12));
            using var aes = new AesGcm(Key, 16);
            aes.Encrypt(box.AsSpan(0, 12), secret, box.AsSpan(28), box.AsSpan(12, 16), Encoding.UTF8.GetBytes(purpose));
            return box;
        }

        public byte[] Unprotect(ReadOnlySpan<byte> box, string purpose)
        {
            var secret = new byte[box.Length - 28];
            using var aes = new AesGcm(Key, 16);
            aes.Decrypt(box[..12], box[28..], box[12..28], secret, Encoding.UTF8.GetBytes(purpose));
            return secret;
        }
    }
}
