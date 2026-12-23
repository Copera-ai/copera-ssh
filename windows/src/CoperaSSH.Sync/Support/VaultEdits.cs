using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>One item to store; a <c>null</c> document removes it.</summary>
internal sealed record ItemWrite(ItemId Id, JsonObject? Document);

/// <summary>From an edited snapshot to the items to store, and from stored items back to a snapshot.</summary>
internal static class VaultEdits
{
    /// <summary>
    /// The writes that turn <paramref name="before"/> into <paramref name="after"/>, and the snapshot they produce: it differs
    /// from <paramref name="after"/> when the tag list item had to follow <see cref="VaultSnapshot.Tags"/>.
    /// </summary>
    internal static (VaultSnapshot Snapshot, IReadOnlyList<ItemWrite> Writes) Changes(VaultSnapshot before, VaultSnapshot after)
    {
        List<ItemWrite> writes = [];
        foreach (var id in before.Items.Keys.Union(after.Items.Keys).Order())
        {
            var old = before.Items.GetValueOrDefault(id);
            var updated = after.Items.GetValueOrDefault(id);
            if (ReferenceEquals(old, updated))
            {
                continue;
            }

            var document = updated is null ? null : ItemDocument.Encode(updated);
            if (old is null || !ItemCodec.SameFields(ItemDocument.Encode(old), document))
            {
                writes.Add(new ItemWrite(id, document));
            }
        }

        return FollowTags(before, after, writes);
    }

    internal static bool IsTagList(VaultItem item) => TagList.IsTagList(item);

    /// <param name="previous">Items keep the dates they had in it: dates are local and not part of a document.</param>
    internal static VaultSnapshot Build(Vault vault, IEnumerable<KeyValuePair<ItemId, JsonObject>> documents, VaultSnapshot previous)
    {
        List<VaultItem> items = [];
        foreach (var (id, document) in documents)
        {
            var item = ItemDocument.Decode(document, id, vault.Id);
            items.Add(previous.Items.TryGetValue(id, out var known) ? item with { Metadata = known.Metadata } : item);
        }

        return VaultSnapshot.Create(vault, items, items.Where(TagList.IsTagList).SelectMany(TagList.Tags));
    }

    /// <summary>
    /// Tags outlive the hosts that use them, in a sealed item of kind <c>tagList</c>. Two devices may each have created one:
    /// readers take them all, and the next write folds the extra ones into the one with the smallest id.
    /// </summary>
    private static (VaultSnapshot Snapshot, IReadOnlyList<ItemWrite> Writes) FollowTags(
        VaultSnapshot before, VaultSnapshot after, List<ItemWrite> writes)
    {
        var lists = after.Items.Values.Where(TagList.IsTagList).OrderBy(item => item.Id).ToList();
        var stored = lists.SelectMany(TagList.Tags).Concat(before.Hosts.SelectMany(host => host.Tags)).ToHashSet();
        if ((lists.Count <= 1 && stored.SetEquals(after.Tags)) || (lists.Count == 0 && after.Tags.Count == 0))
        {
            return (after, writes);
        }

        VaultItem primary = lists.FirstOrDefault() ?? TagList.New(after.Vault.Id);
        primary = primary with { Extras = primary.Extras.With(TagList.TagsField, JsonValue.From(after.Tags)) };
        writes.Add(new ItemWrite(primary.Id, primary.Extras));
        writes.AddRange(lists.Skip(1).Select(extra => new ItemWrite(extra.Id, null)));
        return (after.Remove(lists.Skip(1).Select(extra => extra.Id)).Put(primary), writes);
    }

    private static class TagList
    {
        internal const string TagsField = "tags";

        private const string KindField = "kind";

        internal static UnknownItem New(ObjectId vaultId) => new UnknownItem
        {
            VaultId = vaultId,
            Extras = JsonObject.Empty.With(KindField, JsonValue.From(ItemKind.TagList)),
        };

        internal static bool IsTagList(VaultItem item) => item is UnknownItem && item.Extras[KindField]?.AsString() == ItemKind.TagList;

        internal static IEnumerable<string> Tags(VaultItem item) =>
            item.Extras[TagsField] is JsonArray tags ? tags.Values.Select(tag => tag.AsString()).OfType<string>() : [];
    }
}
