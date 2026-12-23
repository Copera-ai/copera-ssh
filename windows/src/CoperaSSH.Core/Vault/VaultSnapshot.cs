using System.Collections.Immutable;
using CoperaSSH.Crypto;

namespace CoperaSSH.Core;

/// <summary>
/// An immutable view of one vault's items, and the pure edits every repository applies to it. An edit returns a new
/// snapshot, which shares everything it did not change.
/// </summary>
public sealed record VaultSnapshot
{
    private VaultSnapshot(Vault vault) => Vault = vault;

    public Vault Vault { get; init; }

    /// <summary>Every item, <see cref="UnknownItem"/>s included.</summary>
    public ImmutableDictionary<ItemId, VaultItem> Items { get; private init; } = ImmutableDictionary<ItemId, VaultItem>.Empty;

    /// <summary>
    /// Every tag of the vault, sorted without regard to case. A tag outlives the last host that used it and goes away only
    /// from the tag filter.
    /// </summary>
    public ValueList<string> Tags { get; private init; } = [];

    public IEnumerable<Host> Hosts => Items.Values.OfType<Host>();

    public IEnumerable<HostGroup> Groups => Items.Values.OfType<HostGroup>();

    public IEnumerable<KeyItem> Keys => Items.Values.OfType<KeyItem>();

    public IEnumerable<KnownHost> KnownHosts => Items.Values.OfType<KnownHost>();

    public static VaultSnapshot Empty(Vault vault) => new(vault);

    /// <summary>A vault as it was stored: items keep their dates. <paramref name="tags"/> joins the tags of the hosts.</summary>
    public static VaultSnapshot Create(Vault vault, IEnumerable<VaultItem> items, IEnumerable<string> tags)
    {
        var snapshot = Empty(vault);
        snapshot = snapshot with { Items = snapshot.Items.AddRange(items.Select(item => KeyValuePair.Create(item.Id, item))) };
        return snapshot.AddTags(snapshot.Hosts.SelectMany(host => host.Tags).Concat(tags));
    }

    /// <summary>
    /// The item with this id when it is a <typeparamref name="T"/> of this vault. An item that claims another vault is never
    /// a valid reference.
    /// </summary>
    public T? Find<T>(ItemId? id)
        where T : VaultItem =>
        id is { } value && Items.GetValueOrDefault(value) is T item && item.VaultId == Vault.Id ? item : null;

    public bool HasKey(ItemId? id) => Find<KeyItem>(id) is not null;

    /// <summary>The groups down to <paramref name="groupId"/>, root first (breadcrumbs and <c>A › B</c> paths).</summary>
    public IReadOnlyList<HostGroup> PathTo(ItemId? groupId) => [.. ConfigResolver.Ancestors(groupId, this).Reverse()];

    /// <summary>A group and every group below it (cycle-safe).</summary>
    public IReadOnlySet<ItemId> Subtree(ItemId groupId)
    {
        var children = Groups.Where(group => group.ParentId is not null).ToLookup(group => group.ParentId!.Value, group => group.Id);
        HashSet<ItemId> result = [groupId];
        var frontier = new Stack<ItemId>(result);
        while (frontier.TryPop(out var current))
        {
            foreach (var child in children[current].Where(result.Add))
            {
                frontier.Push(child);
            }
        }

        return result;
    }

    /// <summary>The hosts anywhere below a group.</summary>
    public IEnumerable<Host> HostsBelow(ItemId groupId)
    {
        var tree = Subtree(groupId);
        return Hosts.Where(host => host.ParentId is { } parent && tree.Contains(parent));
    }

    /// <summary>True when moving a group under <paramref name="newParent"/> would make it its own ancestor.</summary>
    public bool WouldCreateCycle(ItemId groupId, ItemId? newParent) => newParent is { } parent && Subtree(groupId).Contains(parent);

    /// <summary>Checks an item's references: same vault, right kind, no cycle.</summary>
    /// <exception cref="VaultRepositoryException">The first problem found.</exception>
    public void Validate(VaultItem item)
    {
        if (item is not ConnectionItem connection)
        {
            return;
        }

        if (connection.ParentId is { } parent && Find<HostGroup>(parent) is null)
        {
            throw new VaultRepositoryException(VaultRepositoryError.InvalidReference, parent);
        }

        if (connection.KeyId is { } key && !HasKey(key))
        {
            throw new VaultRepositoryException(VaultRepositoryError.InvalidReference, key);
        }

        if (item is HostGroup && WouldCreateCycle(item.Id, connection.ParentId))
        {
            throw new VaultRepositoryException(VaultRepositoryError.Cycle, item.Id);
        }
    }

    /// <summary>Creates or replaces an item, without validating it. A host's tags are cleaned and added to the vault's.</summary>
    public VaultSnapshot Put(VaultItem item)
    {
        ArgumentNullException.ThrowIfNull(item);
        var stored = item with { Metadata = item.Metadata with { UpdatedAt = DateTimeOffset.UtcNow } };
        if (stored is not Host host)
        {
            return this with { Items = Items.SetItem(stored.Id, stored) };
        }

        host = host with { Tags = [.. host.Tags.Select(tag => tag.Trim()).Where(tag => tag.Length > 0).Distinct()] };
        return (this with { Items = Items.SetItem(host.Id, host) }).AddTags(host.Tags);
    }

    /// <summary>
    /// Removes items; unknown ids are ignored. Removing a group removes its sub-groups, and the hosts inside them move to the
    /// removed group's parent. Removing a key leaves the references to it, which readers treat as unset.
    /// </summary>
    public VaultSnapshot Remove(IEnumerable<ItemId> ids)
    {
        ArgumentNullException.ThrowIfNull(ids);
        var snapshot = this;
        foreach (var id in ids)
        {
            snapshot = snapshot.Items.GetValueOrDefault(id) is HostGroup group
                ? snapshot.RemoveGroup(group)
                : snapshot with { Items = snapshot.Items.Remove(id) };
        }

        return snapshot;
    }

    /// <summary>Adds tags to the vault's list. Blank ones are ignored.</summary>
    public VaultSnapshot AddTags(IEnumerable<string> tags)
    {
        ArgumentNullException.ThrowIfNull(tags);
        return this with
        {
            Tags =
            [
                .. Tags.Concat(tags.Select(tag => tag.Trim()).Where(tag => tag.Length > 0)).Distinct()
                    .Order(StringComparer.CurrentCultureIgnoreCase),
            ],
        };
    }

    /// <summary>Renames a tag on every host; renaming onto an existing tag merges them. A blank name changes nothing.</summary>
    public VaultSnapshot RenameTag(string tag, string newName) =>
        newName.NonBlank() is { } target && target != tag
            ? ReplaceTag(tag, tags => tags.Select(current => current == tag ? target : current).Distinct()).AddTags([target])
            : this;

    /// <summary>Removes a tag from every host and from the list.</summary>
    public VaultSnapshot DeleteTag(string tag) => ReplaceTag(tag, tags => tags.Where(current => current != tag));

    private VaultSnapshot ReplaceTag(string tag, Func<IEnumerable<string>, IEnumerable<string>> replace) => this with
    {
        Items = Items.SetItems(Hosts.Where(host => host.Tags.Contains(tag))
            .Select(host => KeyValuePair.Create<ItemId, VaultItem>(host.Id, host with { Tags = [.. replace(host.Tags)] }))),
        Tags = [.. Tags.Where(current => current != tag)],
    };

    private VaultSnapshot RemoveGroup(HostGroup group) => this with
    {
        Items = Items
            .SetItems(HostsBelow(group.Id).Select(host => KeyValuePair.Create<ItemId, VaultItem>(host.Id, host with { ParentId = group.ParentId })))
            .RemoveRange(Subtree(group.Id)),
    };
}
