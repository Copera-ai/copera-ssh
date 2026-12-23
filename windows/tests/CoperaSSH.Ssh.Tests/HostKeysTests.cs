using System.Buffers.Binary;
using System.Text;

namespace CoperaSSH.Ssh.Tests;

public class HostKeysTests
{
    private static readonly byte[] Ed25519Key = Blob("ssh-ed25519", 1);

    [Fact]
    public void A_stored_key_is_trusted() =>
        Assert.IsType<HostKeyVerdict.Trusted>(HostKeys.Check([Entry(Blob("ssh-ed25519", 9)), Entry(Ed25519Key)], Ed25519Key));

    [Fact]
    public void Another_key_of_a_stored_type_is_a_change()
    {
        var stored = Entry(Blob("ssh-ed25519", 2));

        var verdict = Assert.IsType<HostKeyVerdict.Changed>(HostKeys.Check([Entry(Blob("ssh-rsa", 3)), stored], Ed25519Key));

        Assert.Equal(stored, verdict.Stored);
    }

    [Fact]
    public void A_host_without_keys_is_unknown() =>
        Assert.False(Assert.IsType<HostKeyVerdict.Unknown>(HostKeys.Check([], Ed25519Key)).OtherTypesKnown);

    [Fact]
    public void A_new_type_for_a_known_host_is_unknown_and_says_so() =>
        Assert.True(Assert.IsType<HostKeyVerdict.Unknown>(HostKeys.Check([Entry(Blob("ssh-rsa", 3))], Ed25519Key)).OtherTypesKnown);

    [Theory]
    [InlineData(new byte[0])]
    [InlineData(new byte[] { 0, 0, 0 })]
    [InlineData(new byte[] { 0, 0, 0, 9, 65 })]
    [InlineData(new byte[] { 255, 255, 255, 255, 65 })]
    public void A_malformed_blob_has_no_type(byte[] blob) => Assert.Equal("", HostKeys.WireType(blob));

    [Fact]
    public void Entries_describe_themselves()
    {
        var entry = Entry(Ed25519Key) with { Port = 2222 };

        Assert.Equal(("ED25519", "[server.example]:2222"), (entry.DisplayKeyType, entry.DisplayName));
        Assert.StartsWith("SHA256:", entry.Fingerprint, StringComparison.Ordinal);
        Assert.Equal("server.example", (entry with { Port = 22 }).DisplayName);
        Assert.Equal("", (entry with { PublicKey = "not base64" }).Fingerprint);
    }

    [Fact]
    public async Task The_memory_store_finds_without_case_saves_once_and_removes_one_type()
    {
        var (key, other) = (Entry(Ed25519Key), Entry(Blob("ssh-rsa", 4)));
        var store = new InMemoryKnownHostsStore(key, other);

        await store.SaveAsync(key, default);
        Assert.Equal(2, (await store.FindAsync("SERVER.example", 22, default)).Count);
        Assert.Empty(await store.FindAsync("server.example", 23, default));

        await store.RemoveAsync("Server.Example", 22, "ssh-ed25519", default);
        Assert.Equal([other], store.Entries);
    }

    internal static byte[] Blob(string type, byte fill)
    {
        var blob = new byte[4 + type.Length + 36];
        BinaryPrimitives.WriteInt32BigEndian(blob, type.Length);
        Encoding.ASCII.GetBytes(type, blob.AsSpan(4));
        blob.AsSpan(4 + type.Length).Fill(fill);
        return blob;
    }

    private static KnownHostEntry Entry(byte[] blob) =>
        new("server.example", 22, HostKeys.WireType(blob), Convert.ToBase64String(blob));
}
