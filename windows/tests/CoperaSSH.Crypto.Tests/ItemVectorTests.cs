using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Crypto.Tests;

/// <summary>item and rotation vectors.</summary>
public class ItemVectorTests
{
    [Fact]
    public void Items()
    {
        HashSet<string> kinds = [];
        VectorCase.RunAll("item", vector =>
        {
            switch (vector.Op)
            {
                case "pad":
                    var length = (int)vector.Number("length");
                    using (var padded = ItemPadding.Pad(Fixed.Repeated(vector.Bytes("fill")[0], length)))
                    {
                        vector.Expect("paddedLength", padded.Length);
                        vector.Expect("paddingLength", padded.Length - 4 - length);
                        vector.Expect("paddedSha256", SHA256.HashData(padded.Span));
                        if (vector.HasOutput("padded"))
                        {
                            vector.Expect("padded", padded);
                        }
                    }

                    break;
                case "unpad":
                    vector.Expect("content", ItemPadding.Unpad(vector.Bytes("padded")));
                    break;
                case "seal":
                    using (var key = new VaultKey(vector.Bytes("vk"), vector.Number("keyVersion")))
                    {
                        var cipher = new ItemCipher(vector.Oid("vaultId"), key);
                        var itemId = ItemId.Parse(vector.Text("itemId"));
                        var json = Encoding.UTF8.GetBytes(vector.Text("json"));
                        using var padded = ItemPadding.Pad(json);
                        var sealedItem = cipher.SealPadded(padded.Span, itemId, vector.Bytes("nonce"));
                        vector.Expect("itemKey", key.ItemKey);
                        vector.Expect("padded", padded);
                        vector.Expect("blob", sealedItem.Blob);
                        var item = cipher.Open(sealedItem);
                        Assert.Equal(json, item.Encode());
                        kinds.Add(item.Kind);
                    }

                    break;
                case "open":
                    using (var key = new VaultKey(vector.Bytes("vk"), vector.Number("keyVersion")))
                    {
                        var item = new ItemCipher(vector.Oid("vaultId"), key).Open(
                            new SealedItem(ItemId.Parse(vector.Text("itemId")), vector.Number("keyVersion"), vector.Bytes("blob")));
                        Assert.Equal(Fixed.Plaintext(vector.Output("json").AsString()!), item);
                    }

                    break;
                default:
                    throw VectorCase.UnknownOp(vector);
            }
        });
        Assert.Equal(["group", "host", "key", "knownHost", "snippet"], kinds.Order(StringComparer.Ordinal));
    }

    [Fact]
    public void Rotations() => VectorCase.RunAll("rotation", vector =>
    {
        switch (vector.Op)
        {
            case "rotate":
                VerifyRotation(vector);
                break;
            case "checkItem":
                KeyVersionPolicy.CheckItem(vector.Number("itemKeyVersion"), vector.Number("vaultKeyVersion"));
                break;
            case "classifyItem":
                var readiness = KeyVersionPolicy.ClassifyItem(
                    vector.Number("itemKeyVersion"), vector.Number("vaultKeyVersion"), vector.Number("localMaxKeyVersion"));
                vector.Expect("readiness", readiness == ItemReadiness.Openable ? "openable" : "awaiting-newer-grant");
                break;
            case "acceptGrant":
                vector.Expect("localMaxKeyVersion", KeyVersionPolicy.AcceptGrant(vector.Number("keyVersion"), vector.Number("localMaxKeyVersion")));
                break;
            default:
                throw VectorCase.UnknownOp(vector);
        }
    });

    private static void VerifyRotation(VectorCase vector)
    {
        var vaultId = vector.Oid("vaultId");
        using var current = new VaultKey(vector.Bytes("vk"), vector.Number("keyVersion"));
        using var next = new VaultKey(vector.Bytes("newVk"), vector.Number("newKeyVersion"));
        using var owner = new IdentityKey(P256PrivateKey.FromScalar(vector.Bytes("ownerPrivate")));
        SealedItem[] items = [.. vector.List("items").Select(item =>
            new SealedItem(ItemId.Parse(Text(item, "itemId")), current.KeyVersion, Hex(Text(item, "blob"))))];
        var recipients = vector.List("recipients").Select(recipient =>
            new RotationRecipient(ObjectId.Parse(Text(recipient, "userId")), Hex(Text(recipient, "publicKey"))));
        var nonces = new Queue<byte[]>(vector.List("nonces").Select(nonce => Hex(nonce.AsString()!)));
        var ephemerals = new Queue<byte[]>(vector.List("ephemeralPrivates").Select(scalar => Hex(scalar.AsString()!)));

        var result = VaultRotation.Rotate(
            vaultId, current, next, items, recipients, owner, vector.Oid("ownerId"), nonces.Dequeue, () => P256PrivateKey.FromScalar(ephemerals.Dequeue()));

        Assert.Empty(nonces);
        Assert.Empty(ephemerals);
        var oldCipher = new ItemCipher(vaultId, current);
        var newCipher = new ItemCipher(vaultId, next);
        var expectedItems = result.Items.Select((item, index) =>
        {
            using var before = oldCipher.OpenPadded(items[index]);
            using var after = newCipher.OpenPadded(item);
            Assert.True(before.ContentEquals(after));
            return JsonObject.Empty
                .With("itemId", JsonValue.From(item.Id.ToString()))
                .With("padded", JsonValue.From(Convert.ToHexStringLower(after.Span)))
                .With("blob", JsonValue.From(Convert.ToHexStringLower(item.Blob)));
        });
        var expectedGrants = result.Grants.Select(grant => JsonObject.Empty
            .With("userId", JsonValue.From(grant.UserId.ToString()))
            .With("keyVersion", JsonValue.From(grant.KeyVersion))
            .With("granterId", JsonValue.From(grant.GranterId.ToString()))
            .With("ephemeralPublicKey", JsonValue.From(Convert.ToHexStringLower(grant.EphemeralPublicKey)))
            .With("wrap", JsonValue.From(Convert.ToHexStringLower(grant.Wrap))));
        Assert.Equal(vector.Output("items"), new JsonArray(expectedItems));
        Assert.Equal(vector.Output("grants"), new JsonArray(expectedGrants));
    }

    private static string Text(JsonValue value, string key) => ((JsonObject)value)[key]!.AsString()!;

    private static byte[] Hex(string text) => Convert.FromHexString(text);
}
