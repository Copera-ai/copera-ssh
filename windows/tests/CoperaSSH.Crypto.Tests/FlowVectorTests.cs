using System.Security.Cryptography;

namespace CoperaSSH.Crypto.Tests;

/// <summary>pairing, invitation, pin, pin-tofu and vault-grant vectors.</summary>
public class FlowVectorTests
{
    [Fact]
    public void Pairings()
    {
        List<string> codes = [];
        VectorCase.RunAll("pairing", vector =>
        {
            var device = vector.Bytes("devicePublicKey");
            var nonce = vector.Bytes("nonce");
            switch (vector.Op)
            {
                case "commitment":
                    vector.Expect("commitment", Pairing.Commitment(device, nonce));
                    break;
                case "verifyCommitment":
                    Pairing.VerifyCommitment(vector.Bytes("commitment"), device, nonce);
                    break;
                case "sas":
                    var sas = Pairing.Sas(vector.Oid("requestId"), device, vector.Bytes("approverPublicKey"), nonce);
                    vector.Expect("digest", Pairing.SasDigest(vector.Oid("requestId"), device, vector.Bytes("approverPublicKey"), nonce));
                    vector.Expect("sas", sas);
                    codes.Add(sas);
                    break;
                default:
                    throw VectorCase.UnknownOp(vector);
            }
        });
        Assert.Contains(codes, code => code[0] == '0');
        Assert.All(codes, code => Assert.Matches("^[0-9]{3} [0-9]{3}$", code));
    }

    [Fact]
    public void Invitations() => VectorCase.RunAll("invitation", vector =>
    {
        var invite = vector.Oid("inviteId");
        var vault = vector.Oid("vaultId");
        var invitee = vector.Bytes("inviteePublicKey");
        var inviteeNonce = vector.Bytes("inviteeNonce");
        switch (vector.Op)
        {
            case "commitment":
                vector.Expect("commitment", Invitation.Commitment(invite, vault, invitee, inviteeNonce));
                break;
            case "verifyCommitment":
                Invitation.VerifyCommitment(vector.Bytes("commitment"), invite, vault, invitee, inviteeNonce);
                break;
            case "code":
                var owner = vector.Bytes("ownerPublicKey");
                var ownerNonce = vector.Bytes("ownerNonce");
                vector.Expect("digest", Invitation.CodeDigest(invite, vault, owner, invitee, ownerNonce, inviteeNonce));
                vector.Expect("code", Invitation.SecurityCode(invite, vault, owner, invitee, ownerNonce, inviteeNonce));
                break;
            default:
                throw VectorCase.UnknownOp(vector);
        }
    });

    [Theory]
    [InlineData("pin")]
    [InlineData("pin-tofu")]
    public void Pins(string file) => VectorCase.RunAll(file, vector =>
    {
        // pin.json predates the kinds: everything in it is verified.
        PinKind Kind() => file == "pin" ? PinKind.Verified : Pin.ParseKind(vector.Text("kind"));
        switch (vector.Op)
        {
            case "seal":
                using (var account = new AccountKey(vector.Bytes("mk")))
                {
                    var pin = Pin.Create(
                        Kind(), account, vector.Oid("vaultId"), vector.Oid("subjectUserId"), vector.Bytes("subjectPublicKey"), vector.Bytes("nonce"));
                    vector.Expect("pin", pin);
                    vector.Expect("wrapKey", account.WrapKey);
                    Assert.Equal(Pin.SealedSize, pin.Length);
                }

                break;
            case "open":
                using (var account = new AccountKey(vector.Bytes("mk")))
                {
                    vector.Expect(
                        "subjectPublicKey", Pin.Open(vector.Bytes("pin"), Kind(), account, vector.Oid("vaultId"), vector.Oid("subjectUserId")));
                }

                break;
            case "status":
                var status = Pin.Status(vector.Bytes("pinnedPublicKey"), vector.Bytes("publishedPublicKey"));
                vector.Expect("status", status == PinStatus.Matches ? "matches" : "key-changed");
                break;
            default:
                throw VectorCase.UnknownOp(vector);
        }
    });

    [Fact]
    public void Vault_grants() => VectorCase.RunAll("vault-grant", vector =>
    {
        switch (vector.Op)
        {
            case "grant":
                using (var granter = new IdentityKey(P256PrivateKey.FromScalar(vector.Bytes("granterPrivate"))))
                using (var ephemeral = P256PrivateKey.FromScalar(vector.Bytes("ephemeralPrivate")))
                {
                    var member = vector.Bytes("memberPublicKey");
                    var grant = VaultGrant.Create(
                        new VaultKey(vector.Bytes("vk"), vector.Number("keyVersion")), vector.Oid("vaultId"), granter, vector.Oid("granterId"),
                        vector.Oid("userId"), member, ephemeral, vector.Bytes("nonce"));
                    using var fromEphemeral = ephemeral.Agree(member);
                    using var fromGranter = granter.PrivateKey.Agree(member);
                    vector.Expect("ikm", VaultGrant.InputKeyMaterial(fromEphemeral, fromGranter));
                    vector.Expect("grantKey", VaultGrant.GrantKey(fromEphemeral, fromGranter, ephemeral.PublicKey, granter.PublicKey, member));
                    vector.Expect("granterPublicKey", granter.PublicKey);
                    vector.Expect("ephemeralPublicKey", grant.EphemeralPublicKey);
                    vector.Expect("context", VaultGrant.Context(vector.Oid("vaultId"), vector.Oid("userId"), vector.Number("keyVersion")));
                    vector.Expect("wrap", grant.Wrap);
                }

                break;
            case "open":
                var stored = new VaultGrant
                {
                    UserId = vector.Oid("userId"),
                    KeyVersion = vector.Number("keyVersion"),
                    GranterId = Fixed.OwnerId,
                    EphemeralPublicKey = vector.Bytes("ephemeralPublicKey"),
                    Wrap = vector.Bytes("wrap"),
                };
                using (var member = new IdentityKey(P256PrivateKey.FromScalar(vector.Bytes("memberPrivate"))))
                {
                    vector.Expect("vk", stored.OpenRaw(vector.Oid("vaultId"), member, vector.Bytes("granterPublicKey")).Key);
                }

                break;
            case "context":
                vector.Expect("context", VaultGrant.Context(vector.Oid("vaultId"), vector.Oid("userId"), vector.Number("keyVersion")));
                vector.Expect("keyVersionBytes", Primitives.KeyVersionBytes(vector.Number("keyVersion")));
                break;
            default:
                throw VectorCase.UnknownOp(vector);
        }
    });

    /// <summary>Anchors the primitives outside this code base: RFC 5869 case 1 and the GCM specification's case 14.</summary>
    [Fact]
    public void Platform_primitives_match_published_vectors()
    {
        var okm = HKDF.DeriveKey(
            HashAlgorithmName.SHA256, Fixed.Repeated(0x0B, 22), 42, Convert.FromHexString("000102030405060708090a0b0c"),
            Convert.FromHexString("f0f1f2f3f4f5f6f7f8f9"));
        Assert.Equal("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865", Convert.ToHexStringLower(okm));

        using var gcm = new AesGcm(new byte[32], Protocol.TagSize);
        var ciphertext = new byte[16];
        var tag = new byte[16];
        gcm.Encrypt(new byte[12], new byte[16], ciphertext, tag);
        Assert.Equal("cea7403d4d606b6e074ec5d3baf39d18", Convert.ToHexStringLower(ciphertext));
        Assert.Equal("d0d1c8a799996bf0265b98b5d48ab919", Convert.ToHexStringLower(tag));
    }
}
