using CoperaSSH.Crypto;

namespace CoperaSSH.Core.Tests;

/// <summary>
/// Builds a vault snapshot in memory. Invented labels, <c>*.example.com</c> hosts and documentation addresses only.
/// </summary>
internal sealed class VaultBuilder
{
    private static readonly DateTimeOffset Start = DateTimeOffset.FromUnixTimeSeconds(1_700_000_000);

    internal VaultSnapshot Snapshot { get; private set; } = VaultSnapshot.Empty(NewVault());

    internal ObjectId VaultId => Snapshot.Vault.Id;

    internal static Vault NewVault(string name = "Vault Alpha", VaultKind kind = VaultKind.Personal) => new(ObjectId.NewId(), name, kind);

    internal static ItemMetadata Created(int seconds) => new(Start.AddSeconds(seconds), Start.AddSeconds(seconds));

    internal T Add<T>(T item)
        where T : VaultItem
    {
        Snapshot = Snapshot.Put(item);
        return item;
    }

    internal HostGroup Group(string name, ItemId? parent = null, int created = 0) =>
        Add(new HostGroup { VaultId = VaultId, Name = name, ParentId = parent, Metadata = Created(created) });

    internal Host Host(string? label, string address = "app.example.com", ItemId? parent = null, int created = 0, params string[] tags) =>
        Add(new Host { VaultId = VaultId, Address = address, Label = label, ParentId = parent, Tags = [.. tags], Metadata = Created(created) });

    internal KeyItem Key(string label) => Add(NewKey(VaultId, label));

    internal static KeyItem NewKey(ObjectId vaultId, string label = "Deploy Key") =>
        new() { VaultId = vaultId, Label = label, KeyType = "ssh-ed25519", PrivateKey = "fixture-private", PublicKey = "fixture-public" };

    internal EffectiveConfig Resolve(Host host) => ConfigResolver.Resolve(host, Snapshot);
}
