using System.Globalization;
using CoperaSSH.Crypto;

namespace CoperaSSH.Core;

/// <summary>Sort orders of the toolbar sort menu.</summary>
public enum ItemSort
{
    NameAscending,
    NameDescending,
    Newest,
    Oldest,
}

/// <summary>What the hosts grid shows for one location, search and tag filter.</summary>
/// <param name="Breadcrumb">The groups down to the location, root first; empty at the root.</param>
public sealed record HostListing(IReadOnlyList<HostGroup> Groups, IReadOnlyList<Host> Hosts, IReadOnlyList<HostGroup> Breadcrumb);

/// <summary>Search, filter and sort rules for the hosts grid.</summary>
public static class HostQuery
{
    /// <summary>Case does not matter and numbers compare by value: <c>web2</c> comes before <c>Web10</c>.</summary>
    private static readonly StringComparer Names =
        StringComparer.Create(CultureInfo.CurrentCulture, CompareOptions.IgnoreCase | CompareOptions.NumericOrdering);

    public static string TitleOf(ItemSort sort) => sort switch
    {
        ItemSort.NameAscending => "A-Z",
        ItemSort.NameDescending => "Z-A",
        ItemSort.Newest => "Newest to oldest",
        ItemSort.Oldest => "Oldest to newest",
        _ => throw new ArgumentOutOfRangeException(nameof(sort)),
    };

    /// <summary>
    /// The grid content. At the root (<paramref name="location"/> <c>null</c>): every host of the vault, flattened, and only
    /// the top-level groups. Inside a group: its direct sub-groups and hosts. While searching, groups are hidden and hosts
    /// match anywhere below the location.
    /// </summary>
    public static HostListing Listing(
        VaultSnapshot snapshot, ItemId? location, string search = "", string? tag = null, ItemSort sort = ItemSort.Newest)
    {
        ArgumentNullException.ThrowIfNull(snapshot);
        var searching = !string.IsNullOrWhiteSpace(search);
        IEnumerable<Host> hosts;
        if (location is not { } group)
        {
            hosts = snapshot.Hosts;
        }
        else
        {
            hosts = searching ? snapshot.HostsBelow(group) : snapshot.Hosts.Where(host => host.ParentId == group);
        }

        hosts = hosts.Where(host => Matches(host, search) && (tag is null || host.Tags.Contains(tag)));
        var groups = searching || tag is not null ? [] : snapshot.Groups.Where(candidate =>
            location is null ? snapshot.Find<HostGroup>(candidate.ParentId) is null : candidate.ParentId == location);
        return new HostListing(
            Sorted(groups, sort, candidate => candidate.Name), Sorted(hosts, sort, host => host.DisplayName), snapshot.PathTo(location));
    }

    /// <summary>The label or address contains the query, ignoring case and accents.</summary>
    public static bool Matches(Host host, string query)
    {
        ArgumentNullException.ThrowIfNull(host);
        return query.NonBlank() is not { } needle || Contains(host.DisplayName, needle) || Contains(host.Address, needle);
    }

    /// <summary>Hosts matching a palette or New-tab search (label, address, tags), best matches first.</summary>
    public static IReadOnlyList<Host> Search(IEnumerable<Host> hosts, string query, int limit = 20)
    {
        var needle = query.NonBlank() ?? "";
        int? Rank(Host host)
        {
            if (host.DisplayName.StartsWith(needle, StringComparison.CurrentCultureIgnoreCase))
            {
                return 0;
            }

            if (host.Address.StartsWith(needle, StringComparison.CurrentCultureIgnoreCase))
            {
                return 1;
            }

            return Matches(host, needle) || host.Tags.Any(tag => Contains(tag, needle)) ? 2 : null;
        }

        return
        [
            .. hosts.Select(host => (Rank: Rank(host), Host: host)).Where(match => match.Rank is not null)
                .OrderBy(match => match.Rank).ThenBy(match => match.Host.DisplayName, Names).ThenBy(match => match.Host.Id)
                .Take(limit).Select(match => match.Host),
        ];
    }

    public static IReadOnlyList<KeyItem> Sorted(IEnumerable<KeyItem> keys, ItemSort sort) => Sorted(keys, sort, key => key.Label);

    /// <summary>Known hosts are dated by when they were trusted, not by when this device first saw the item.</summary>
    public static IReadOnlyList<KnownHost> Sorted(IEnumerable<KnownHost> knownHosts, ItemSort sort) =>
        Sorted(knownHosts, sort, knownHost => knownHost.DisplayName, knownHost => knownHost.AddedAt);

    /// <summary>Card subtitle: <c>ssh</c>, then the username or the key label, then the tags (<c>ssh, root, prod</c>).</summary>
    public static string Subtitle(Host host, VaultSnapshot snapshot)
    {
        ArgumentNullException.ThrowIfNull(host);
        ArgumentNullException.ThrowIfNull(snapshot);
        var config = ConfigResolver.Resolve(host, snapshot);
        var login = config.Username ?? snapshot.Find<KeyItem>(config.KeyId)?.Label;
        string[] parts = login is null ? ["ssh", .. host.Tags] : ["ssh", login, .. host.Tags];
        return string.Join(", ", parts);
    }

    /// <summary><c>1 Host</c>, <c>2 Hosts</c> for group cards.</summary>
    public static string HostCountText(int count) => count == 1 ? "1 Host" : $"{count} Hosts";

    private static IReadOnlyList<T> Sorted<T>(
        IEnumerable<T> items, ItemSort sort, Func<T, string> name, Func<T, DateTimeOffset>? date = null)
        where T : VaultItem
    {
        date ??= item => item.Metadata.CreatedAt;
        var ordered = sort switch
        {
            ItemSort.NameAscending => items.OrderBy(name, Names),
            ItemSort.NameDescending => items.OrderByDescending(name, Names),
            ItemSort.Newest => items.OrderByDescending(date),
            ItemSort.Oldest => items.OrderBy(date),
            _ => throw new ArgumentOutOfRangeException(nameof(sort)),
        };
        return [.. ordered.ThenBy(item => item.Id)];
    }

    private static bool Contains(string text, string needle) => CultureInfo.CurrentCulture.CompareInfo.IndexOf(
        text, needle, CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) >= 0;
}
