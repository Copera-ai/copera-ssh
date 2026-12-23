using CoperaSSH.Crypto;

namespace CoperaSSH.Core;

public enum ConfigSourceKind
{
    /// <summary>Nothing sets it.</summary>
    Unset,

    /// <summary>The built-in default (port 22).</summary>
    Default,
    Host,
    Group,
}

/// <summary>Where an effective value came from. <paramref name="GroupId"/> only for <see cref="ConfigSourceKind.Group"/>.</summary>
public readonly record struct ConfigSource(ConfigSourceKind Kind, ItemId? GroupId = null);

/// <summary>The connection settings a host actually uses after inheritance. Holds a password: never logged.</summary>
public sealed record EffectiveConfig
{
    public const int DefaultPort = 22;
    public const int MinPort = 1;
    public const int MaxPort = 65_535;

    public int Port { get; init; } = DefaultPort;

    public string? Username { get; init; }

    public string? Password { get; init; }

    public ItemId? KeyId { get; init; }

    public ConfigSource PortSource { get; init; }

    public ConfigSource UsernameSource { get; init; }

    public ConfigSource PasswordSource { get; init; }

    public ConfigSource KeySource { get; init; }

    public override string ToString() => "EffectiveConfig(redacted)";
}

/// <summary>
/// Resolves port, username, password and key through nested groups: the host's own value wins, then the nearest ancestor
/// group that sets the field, then the default. A <c>KeyId</c> that is not a key of the same vault counts as unset and the
/// walk continues (docs/E2E.md §10).
/// </summary>
public static class ConfigResolver
{
    public static EffectiveConfig Resolve(Host host, VaultSnapshot snapshot)
    {
        ArgumentNullException.ThrowIfNull(host);
        ArgumentNullException.ThrowIfNull(snapshot);
        ConnectionItem[] chain = [host, .. Ancestors(host.ParentId, snapshot)];
        var port = Array.Find(chain, item => item.Port is not null);
        var username = Array.Find(chain, item => item.Username.NonBlank() is not null);
        var password = Array.Find(chain, item => !string.IsNullOrEmpty(item.Password));
        var key = Array.Find(chain, item => snapshot.HasKey(item.KeyId));
        return new EffectiveConfig
        {
            Port = port?.Port ?? EffectiveConfig.DefaultPort,
            PortSource = SourceOf(port, ConfigSourceKind.Default),
            Username = username?.Username.NonBlank(),
            UsernameSource = SourceOf(username),
            Password = password?.Password,
            PasswordSource = SourceOf(password),
            KeyId = key?.KeyId,
            KeySource = SourceOf(key),
        };
    }

    /// <summary>
    /// The groups from <paramref name="start"/> up to the root, nearest first. Stops at a missing group and at a cycle.
    /// </summary>
    public static IReadOnlyList<HostGroup> Ancestors(ItemId? start, VaultSnapshot snapshot)
    {
        ArgumentNullException.ThrowIfNull(snapshot);
        List<HostGroup> chain = [];
        HashSet<ItemId> seen = [];
        for (var cursor = start; snapshot.Find<HostGroup>(cursor) is { } group && seen.Add(group.Id); cursor = group.ParentId)
        {
            chain.Add(group);
        }

        return chain;
    }

    private static ConfigSource SourceOf(ConnectionItem? item, ConfigSourceKind fallback = ConfigSourceKind.Unset) => item switch
    {
        null => new ConfigSource(fallback),
        HostGroup group => new ConfigSource(ConfigSourceKind.Group, group.Id),
        _ => new ConfigSource(ConfigSourceKind.Host),
    };
}
