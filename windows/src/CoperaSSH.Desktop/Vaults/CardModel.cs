using System.Collections.ObjectModel;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Keys;

namespace CoperaSSH.Desktop;

public enum CardKind
{
    Group,
    Host,
    Key,
    KnownHost,
}

/// <summary>One card of a grid: icon, title, and a line below it.</summary>
public sealed record CardModel(ItemId Id, CardKind Kind, string Title, string Subtitle)
{
    public string? ToolTip { get; init; }

    /// <summary>What a screen reader says.</summary>
    public string AccessibleName => Subtitle.Length == 0 ? $"{KindName} {Title}" : $"{KindName} {Title}, {Subtitle}";

    private string KindName => Kind switch
    {
        CardKind.Group => "Group",
        CardKind.Host => "Host",
        CardKind.Key => "Key",
        CardKind.KnownHost => "Known host",
        _ => throw new InvalidOperationException(),
    };

    public static CardModel For(HostGroup group, VaultSnapshot snapshot)
    {
        ArgumentNullException.ThrowIfNull(group);
        ArgumentNullException.ThrowIfNull(snapshot);
        return new CardModel(group.Id, CardKind.Group, group.Name, HostQuery.HostCountText(snapshot.HostsBelow(group.Id).Count()));
    }

    public static CardModel For(Host host, VaultSnapshot snapshot)
    {
        ArgumentNullException.ThrowIfNull(host);
        return new CardModel(host.Id, CardKind.Host, host.DisplayName, HostQuery.Subtitle(host, snapshot)) { ToolTip = host.Comment.NonBlank() };
    }

    public static CardModel For(KeyItem key)
    {
        ArgumentNullException.ThrowIfNull(key);
        return new CardModel(key.Id, CardKind.Key, key.Label, $"Type {key.TypeDisplayName}");
    }

    public static CardModel For(KnownHost knownHost)
    {
        ArgumentNullException.ThrowIfNull(knownHost);
        return new CardModel(knownHost.Id, CardKind.KnownHost, knownHost.DisplayName, knownHost.KeyType)
        {
            ToolTip = SshFingerprint.Sha256OfBase64(knownHost.PublicKey),
        };
    }
}

/// <summary>A titled part of a grid.</summary>
public sealed class CardSection(string title) : ObservableCollection<CardModel>
{
    public string Title { get; } = title;

    /// <summary>What a screen reader says for the section.</summary>
    public override string ToString() => Title;
}
