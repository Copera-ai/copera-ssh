using CoperaSSH.Keys;

namespace CoperaSSH.Ssh;

/// <summary>One trusted host key.</summary>
/// <param name="Host">As the user typed it, without brackets or port.</param>
/// <param name="Port">Port.</param>
/// <param name="KeyType">Wire type, such as <c>ssh-ed25519</c>.</param>
/// <param name="PublicKey">Base64 of the key blob, as in a <c>known_hosts</c> line.</param>
public sealed record KnownHostEntry(string Host, int Port, string KeyType, string PublicKey)
{
    /// <summary><c>SHA256:…</c>; empty when the stored key is not base64.</summary>
    public string Fingerprint => SshFingerprint.Sha256OfBase64(PublicKey) ?? "";

    /// <summary><c>ED25519</c>, <c>ECDSA</c>, <c>RSA</c>.</summary>
    public string DisplayKeyType => HostKeys.DisplayType(KeyType);

    /// <summary><c>host</c>, or <c>[host]:port</c> when the port is not 22.</summary>
    public string DisplayName => HostKeys.DisplayName(Host, Port);
}

/// <summary>Where trusted host keys live; the vaults implement it. Called on background threads.</summary>
public interface IKnownHostsStore
{
    /// <summary>Every key trusted for this host and port. Host names compare without case.</summary>
    Task<IReadOnlyList<KnownHostEntry>> FindAsync(string host, int port, CancellationToken cancellationToken);

    /// <summary>Adds a key; one that is already there is not duplicated.</summary>
    Task SaveAsync(KnownHostEntry entry, CancellationToken cancellationToken);

    /// <summary>Removes the keys of one wire type for this host and port.</summary>
    Task RemoveAsync(string host, int port, string keyType, CancellationToken cancellationToken);
}

/// <summary>The reference implementation. Keys last as long as the object.</summary>
public sealed class InMemoryKnownHostsStore : IKnownHostsStore
{
    private readonly Lock _lock = new();
    private readonly List<KnownHostEntry> _entries;

    public InMemoryKnownHostsStore(params IEnumerable<KnownHostEntry> entries) => _entries = [.. entries];

    public IReadOnlyList<KnownHostEntry> Entries
    {
        get
        {
            lock (_lock)
            {
                return [.. _entries];
            }
        }
    }

    public Task<IReadOnlyList<KnownHostEntry>> FindAsync(string host, int port, CancellationToken cancellationToken) =>
        Task.FromResult<IReadOnlyList<KnownHostEntry>>([.. Entries.Where(entry => IsFor(entry, host, port))]);

    public Task SaveAsync(KnownHostEntry entry, CancellationToken cancellationToken)
    {
        lock (_lock)
        {
            if (!_entries.Contains(entry))
            {
                _entries.Add(entry);
            }
        }

        return Task.CompletedTask;
    }

    public Task RemoveAsync(string host, int port, string keyType, CancellationToken cancellationToken)
    {
        lock (_lock)
        {
            _entries.RemoveAll(entry => IsFor(entry, host, port) && entry.KeyType == keyType);
        }

        return Task.CompletedTask;
    }

    private static bool IsFor(KnownHostEntry entry, string host, int port) =>
        entry.Port == port && string.Equals(entry.Host, host, StringComparison.OrdinalIgnoreCase);
}
