using System.Collections.Concurrent;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Ssh;

namespace CoperaSSH.Desktop;

/// <summary>
/// The trusted host keys, as items of the vaults: the only place the app looks at. A key trusted in any vault the user can
/// read is trusted. A new one goes to the vault of the host being connected to, or else to the one on screen.
/// </summary>
public sealed class VaultKnownHosts(IVaultRepository repository) : IKnownHostsStore
{
    private readonly ConcurrentDictionary<string, ObjectId> _destinations = new(StringComparer.OrdinalIgnoreCase);
    private readonly Lock _gate = new();
    private ObjectId? _fallback;

    /// <summary>The vault on screen, for connections that belong to no vault.</summary>
    public void SetFallback(ObjectId vaultId)
    {
        lock (_gate)
        {
            _fallback = vaultId;
        }
    }

    /// <summary>Call before connecting to a saved host.</summary>
    public void Route(string host, int port, ObjectId vaultId) => _destinations[Key(host, port)] = vaultId;

    public async Task<IReadOnlyList<KnownHostEntry>> FindAsync(string host, int port, CancellationToken cancellationToken) =>
        [.. (await MatchingAsync(host, port).ConfigureAwait(false)).Select(ToEntry).Distinct()];

    public async Task SaveAsync(KnownHostEntry entry, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(entry);
        var vaultId = await DestinationAsync(entry).ConfigureAwait(false);
        var snapshot = await repository.GetSnapshotAsync(vaultId).ConfigureAwait(false);
        if (!snapshot.KnownHosts.Any(item => IsFor(item, entry.Host, entry.Port) && item.PublicKey == entry.PublicKey))
        {
            await repository.SaveAsync(new KnownHost
            {
                VaultId = vaultId,
                HostPattern = entry.Host,
                Port = entry.Port,
                KeyType = entry.KeyType,
                PublicKey = entry.PublicKey,
            }).ConfigureAwait(false);
        }
    }

    public async Task RemoveAsync(string host, int port, string keyType, CancellationToken cancellationToken)
    {
        var items = (await MatchingAsync(host, port).ConfigureAwait(false)).Where(item => item.KeyType == keyType);
        foreach (var vault in items.GroupBy(item => item.VaultId))
        {
            await repository.RemoveAsync([.. vault.Select(item => item.Id)], vault.Key).ConfigureAwait(false);
        }
    }

    private static KnownHostEntry ToEntry(KnownHost item) => new(item.HostPattern, item.Port, item.KeyType, item.PublicKey);

    private static bool IsFor(KnownHost item, string host, int port) =>
        item.Port == port && item.HostPattern.Equals(host, StringComparison.OrdinalIgnoreCase);

    private static string Key(string host, int port) => $"{host}:{port}";

    private async Task<List<KnownHost>> MatchingAsync(string host, int port)
    {
        List<KnownHost> found = [];
        foreach (var vault in await repository.GetVaultsAsync().ConfigureAwait(false))
        {
            var snapshot = await repository.GetSnapshotAsync(vault.Id).ConfigureAwait(false);
            found.AddRange(snapshot.KnownHosts.Where(item => IsFor(item, host, port)).OrderBy(item => item.AddedAt));
        }

        return found;
    }

    private async Task<ObjectId> DestinationAsync(KnownHostEntry entry)
    {
        if (_destinations.TryGetValue(Key(entry.Host, entry.Port), out var routed))
        {
            return routed;
        }

        lock (_gate)
        {
            if (_fallback is { } fallback)
            {
                return fallback;
            }
        }

        return (await repository.GetVaultsAsync().ConfigureAwait(false))[0].Id;
    }
}
