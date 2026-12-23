using System.Security.Cryptography;

namespace CoperaSSH.Crypto.Tests;

/// <summary>hkdf, seal, recovery, identity and device-grant vectors.</summary>
public class KeyVectorTests
{
    [Fact]
    public void Every_vector_file_has_a_runner()
    {
        string[] covered =
        [
            "device-grant", "hkdf", "identity", "invitation", "item", "pairing", "pin", "pin-tofu", "recovery", "rotation", "seal", "vault-grant",
        ];
        Assert.Equal(covered, Directory.GetFiles(VectorCase.Directory, "*.json").Select(Path.GetFileNameWithoutExtension).Order(StringComparer.Ordinal));
    }

    [Fact]
    public void Hkdf() => VectorCase.RunAll("hkdf", vector =>
    {
        switch (vector.Op)
        {
            case "hkdf":
                Assert.StartsWith(Protocol.LabelPrefix, vector.Text("info"), StringComparison.Ordinal);
                using (var ikm = new SecretBytes(vector.Bytes("ikm")))
                {
                    vector.Expect("okm", Primitives.Hkdf(ikm, vector.Text("info")[Protocol.LabelPrefix.Length..], vector.Bytes("salt")));
                }

                break;
            case "sha256":
                vector.Expect("hash", SHA256.HashData(vector.Bytes("data")));
                vector.Expect("hash", Fixed.Account().OwnerProofHash);
                break;
            default:
                throw VectorCase.UnknownOp(vector);
        }
    });

    [Fact]
    public void Seals()
    {
        HashSet<string> labels = [];
        VectorCase.RunAll("seal", vector =>
        {
            var label = Enum.GetValues<SealLabel>().Single(value => Seal.NameOf(value) == vector.Text("label"));
            using var key = new SecretBytes(vector.Bytes("key"));
            var context = vector.Bytes("context");
            switch (vector.Op)
            {
                case "seal":
                    labels.Add(vector.Text("label"));
                    var blob = Seal.Protect(vector.Bytes("plaintext"), key, label, context, vector.Bytes("nonce"));
                    vector.Expect("blob", blob);
                    Assert.Equal(vector.Bytes("plaintext"), Seal.Open(blob, key, label, context).Span);
                    break;
                case "open":
                    Seal.Open(vector.Bytes("blob"), key, label, context);
                    break;
                default:
                    throw VectorCase.UnknownOp(vector);
            }
        });
        // pin-tofu (v1 rev 2) has its own file, so that seal.json stays byte-identical.
        Assert.Equal(Enum.GetValues<SealLabel>().Select(Seal.NameOf).Except(["pin-tofu"]).Order(), labels.Order());
    }

    [Fact]
    public void Recovery() => VectorCase.RunAll("recovery", vector =>
    {
        switch (vector.Op)
        {
            case "encode":
                using (var key = new RecoveryKey(vector.Bytes("rk")))
                {
                    vector.Expect("recoveryKey", key.Encoded);
                    vector.Expect("recoveryKEK", key.DeriveKek());
                }

                break;
            case "decode":
                using (var key = RecoveryKey.Parse(vector.Text("text")))
                {
                    vector.Expect("rk", key.Bytes);
                }

                break;
            case "wrap":
                using (var key = new RecoveryKey(vector.Bytes("rk")))
                {
                    vector.Expect("recoveryKEK", key.DeriveKek());
                    vector.Expect("recoveryWrap", key.Wrap(new AccountKey(vector.Bytes("mk")), vector.Oid("userId"), vector.Bytes("nonce")));
                }

                break;
            case "unwrap":
                using (var key = new RecoveryKey(vector.Bytes("rk")))
                {
                    vector.Expect("mk", key.Unwrap(vector.Bytes("recoveryWrap"), vector.Oid("userId")).Export());
                }

                break;
            default:
                throw VectorCase.UnknownOp(vector);
        }
    });

    [Fact]
    public void Identity() => VectorCase.RunAll("identity", vector =>
    {
        using var account = new AccountKey(vector.Bytes("mk"));
        switch (vector.Op)
        {
            case "wrap":
                using (var identity = new IdentityKey(P256PrivateKey.FromScalar(vector.Bytes("identityPrivate"))))
                {
                    vector.Expect("identityPrivateWrap", identity.Wrap(account, vector.Oid("userId"), vector.Bytes("nonce")));
                    vector.Expect("identityPublicKey", identity.PublicKey);
                    vector.Expect("wrapKey", account.WrapKey);
                    vector.Expect("ownerProof", account.OwnerProof);
                    vector.Expect("ownerProofHash", account.OwnerProofHash);
                    Assert.Equal(Base64Url.Encode(account.OwnerProof), account.OwnerProofHeader);
                }

                break;
            case "verify":
                var bundle = new ServerKeyBundle
                {
                    IdentityPublicKey = vector.Bytes("identityPublicKey"),
                    IdentityPrivateWrap = vector.Bytes("identityPrivateWrap"),
                    RecoveryWrap = [],
                    OwnerProofHash = vector.Bytes("ownerProofHash"),
                };
                using (var identity = account.Verify(bundle, vector.Oid("userId")))
                {
                    vector.Expect("identityPrivate", identity.PrivateKey.ExportScalar());
                }

                break;
            default:
                throw VectorCase.UnknownOp(vector);
        }
    });

    [Fact]
    public void Device_grants() => VectorCase.RunAll("device-grant", vector =>
    {
        switch (vector.Op)
        {
            case "grant":
                using (var device = P256PrivateKey.FromScalar(vector.Bytes("devicePrivate")))
                using (var ephemeral = P256PrivateKey.FromScalar(vector.Bytes("ephemeralPrivate")))
                {
                    var grant = DeviceGrant.Create(
                        new AccountKey(vector.Bytes("mk")), vector.Oid("deviceId"), device.PublicKey, ephemeral, vector.Bytes("nonce"));
                    using var secret = ephemeral.Agree(device.PublicKey);
                    vector.Expect("devicePublicKey", device.PublicKey);
                    vector.Expect("approverPublicKey", grant.ApproverPublicKey);
                    vector.Expect("sharedSecret", secret);
                    vector.Expect("sharedSecret", device.Agree(ephemeral.PublicKey));
                    var salt = DeviceGrant.Salt(ephemeral.PublicKey, device.PublicKey);
                    vector.Expect("grantKey", Primitives.Hkdf(secret, Primitives.Derivation.DeviceGrant, salt));
                    vector.Expect("grantKey", new SoftwareDeviceKey(device).DeriveKey(
                        ephemeral.PublicKey, salt, Primitives.Label(Primitives.Derivation.DeviceGrant)));
                    vector.Expect("wrap", grant.Wrap);
                }

                break;
            case "open":
                using (var device = SoftwareDeviceKey.FromScalar(vector.Bytes("devicePrivate")))
                {
                    vector.Expect("mk", DeviceGrant.Open(
                        vector.Bytes("wrap"), vector.Bytes("approverPublicKey"), device, vector.Oid("deviceId")).Export());
                }

                break;
            default:
                throw VectorCase.UnknownOp(vector);
        }
    });
}
