using System.Buffers.Binary;
using System.Text;

namespace CoperaSSH.Crypto.Tests;

/// <summary>The fixed inputs of docs/vectors/README.md. None of them is a real key.</summary>
internal static class Fixed
{
    internal static readonly byte[] Mk = Range(0x00, 32);
    internal static readonly byte[] Vk = Range(0x20, 32);
    internal static readonly byte[] Rk = Range(0x60, 30);
    internal static readonly byte[] MkInvitee = Range(0x80, 32);

    internal static readonly ObjectId OwnerId = ObjectId.Parse("65a000000000000000000001");
    internal static readonly ObjectId InviteeId = ObjectId.Parse("65a000000000000000000002");
    internal static readonly ObjectId DeviceA = ObjectId.Parse("65a000000000000000000011");
    internal static readonly ObjectId DeviceD = ObjectId.Parse("65a000000000000000000012");
    internal static readonly ObjectId VaultId = ObjectId.Parse("65a000000000000000000021");
    internal static readonly ObjectId OtherVaultId = ObjectId.Parse("65a000000000000000000022");
    internal static readonly ObjectId InviteId = ObjectId.Parse("65a000000000000000000031");
    internal static readonly ObjectId RequestId = ObjectId.Parse("65a000000000000000000041");
    internal static readonly ItemId Item = ItemId.Parse("AAECAwQFBgcICQoLDA0ODw");
    internal static readonly ItemId OtherItem = ItemId.FromBytes(Range(0xF0, 16));

    internal static byte[] Range(int first, int count) => [.. Enumerable.Range(first, count).Select(value => (byte)value)];

    internal static byte[] Repeated(byte value, int count = 32) => [.. Enumerable.Repeat(value, count)];

    internal static IdentityKey Owner() => Identity(0x11);

    internal static IdentityKey Invitee() => Identity(0x22);

    internal static IdentityKey Identity(byte scalar) => new(P256PrivateKey.FromScalar(Repeated(scalar)));

    internal static SoftwareDeviceKey DeviceKeyA() => SoftwareDeviceKey.FromScalar(Repeated(0x33));

    internal static SoftwareDeviceKey DeviceKeyD() => SoftwareDeviceKey.FromScalar(Repeated(0x44));

    internal static AccountKey Account() => new(Mk);

    internal static AccountKey InviteeAccount() => new(MkInvitee);

    internal static VaultKey Vault(long keyVersion = 1) => new(Vk, keyVersion);

    internal static ItemPlaintext Plaintext(string json) => ItemPlaintext.Parse(Encoding.UTF8.GetBytes(json));

    internal static byte[] GcmNonce(int counter)
    {
        var nonce = new byte[Protocol.GcmNonceSize];
        BinaryPrimitives.WriteInt32BigEndian(nonce.AsSpan(8), counter);
        return nonce;
    }

    /// <summary>Asserts that <paramref name="action"/> fails with the spec error <paramref name="code"/>.</summary>
    internal static void Fails(string code, Action action) => Assert.Equal(code, Assert.Throws<VaultCryptoException>(action).Code);
}
