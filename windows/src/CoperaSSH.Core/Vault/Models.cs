using CoperaSSH.Crypto;

namespace CoperaSSH.Core;

public enum VaultKind
{
    Personal,
    Shared,
}

/// <summary>
/// A vault: the unit of encryption and sharing. Every item belongs to exactly one vault and its references (<c>ParentId</c>,
/// <c>KeyId</c>) never point outside it (docs/E2E.md §8.2, §10).
/// </summary>
public sealed record Vault(ObjectId Id, string Name, VaultKind Kind)
{
    /// <summary>Lenient: an unknown server value reads as shared, the safer assumption for UI text.</summary>
    public static VaultKind ParseKind(string value) => value == "personal" ? VaultKind.Personal : VaultKind.Shared;
}

/// <summary>Local bookkeeping that is not part of the item JSON (the server stamps its own timestamps).</summary>
public readonly record struct ItemMetadata(DateTimeOffset CreatedAt, DateTimeOffset UpdatedAt)
{
    public static ItemMetadata Now()
    {
        var now = DateTimeOffset.UtcNow;
        return new ItemMetadata(now, now);
    }
}

/// <summary>
/// One vault item. Immutable, compared by value. Plaintext secrets live here in memory only, so
/// <see cref="ToString"/> prints nothing but the kind and the id.
/// </summary>
public abstract record VaultItem
{
    public ItemId Id { get; init; } = ItemId.NewId();

    public required ObjectId VaultId { get; init; }

    public ItemMetadata Metadata { get; init; } = ItemMetadata.Now();

    /// <summary>
    /// Fields this client does not model (including the reserved <c>jumpHostIds</c>, <c>agentForwarding</c> and <c>env</c>),
    /// written back unchanged.
    /// </summary>
    public JsonObject Extras { get; init; } = JsonObject.Empty;

    public sealed override string ToString() => $"{GetType().Name}({Id})";
}

/// <summary>What a host and a group both define: a place in the tree and SSH settings.</summary>
public abstract record ConnectionItem : VaultItem
{
    /// <summary>The group this item is in; <c>null</c> at the root.</summary>
    public ItemId? ParentId { get; init; }

    public int? Port { get; init; }

    public string? Username { get; init; }

    public string? Password { get; init; }

    public ItemId? KeyId { get; init; }
}

/// <summary>An SSH host (<c>kind: "host"</c>).</summary>
public sealed record Host : ConnectionItem
{
    public required string Address { get; init; }

    public string? Label { get; init; }

    public string? Comment { get; init; }

    public string? StartupCommand { get; init; }

    public ValueList<string> Tags { get; init; } = [];

    /// <summary>A <see cref="TerminalTheme.Id"/>.</summary>
    public string? TerminalTheme { get; init; }

    /// <summary>Card title: the label, or the address when the label is blank.</summary>
    public string DisplayName => Label.NonBlank() ?? Address;
}

/// <summary>
/// A folder of hosts (<c>kind: "group"</c>). Every descendant inherits its SSH settings; the nearest group that sets a
/// field wins (<see cref="ConfigResolver"/>).
/// </summary>
public sealed record HostGroup : ConnectionItem
{
    public required string Name { get; init; }

    /// <summary>True when the group sets any SSH default (the "SSH defaults" section is shown).</summary>
    public bool HasSshDefaults =>
        Port is not null || Username.NonBlank() is not null || Password.NonBlank() is not null || KeyId is not null;
}

/// <summary>A private key stored in the vault (<c>kind: "key"</c>).</summary>
public sealed record KeyItem : VaultItem
{
    public required string Label { get; init; }

    /// <summary>OpenSSH algorithm name (<c>ssh-ed25519</c>, <c>ecdsa-sha2-nistp256</c>, <c>ssh-rsa</c>, …).</summary>
    public required string KeyType { get; init; }

    public string PrivateKey { get; init; } = "";

    public string PublicKey { get; init; } = "";

    public string? Passphrase { get; init; }

    /// <summary>Short type for card subtitles: <c>ED25519</c>, <c>ECDSA</c>, <c>RSA</c>, or the raw name.</summary>
    public string TypeDisplayName => KeyType switch
    {
        "ssh-ed25519" => "ED25519",
        "ssh-rsa" or "rsa-sha2-256" or "rsa-sha2-512" => "RSA",
        _ => KeyType.StartsWith("ecdsa-", StringComparison.Ordinal) ? "ECDSA" : KeyType.ToUpperInvariant(),
    };
}

/// <summary>A trusted host key (<c>kind: "knownHost"</c>).</summary>
public sealed record KnownHost : VaultItem
{
    public required string HostPattern { get; init; }

    public int Port { get; init; } = EffectiveConfig.DefaultPort;

    public required string KeyType { get; init; }

    /// <summary>Standard base64 key blob, as in <c>known_hosts</c>.</summary>
    public required string PublicKey { get; init; }

    public DateTimeOffset AddedAt { get; init; } = DateTimeOffset.UtcNow;

    /// <summary><c>host</c>, or <c>[host]:port</c> when the port is not 22 (the <c>known_hosts</c> notation).</summary>
    public string DisplayName => Port == EffectiveConfig.DefaultPort ? HostPattern : $"[{HostPattern}]:{Port}";
}

/// <summary>
/// An item this client cannot model: a kind it does not know, or a known kind without its required fields. The whole
/// document is in <see cref="VaultItem.Extras"/>, stored and re-sealed untouched, never shown.
/// </summary>
public sealed record UnknownItem : VaultItem;

public static class TextExtensions
{
    /// <summary>The text without surrounding whitespace, or <c>null</c> when that leaves nothing.</summary>
    public static string? NonBlank(this string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();
}
