using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

/// <summary>The items of a vault of this PC, as they go into an account.</summary>
internal static class LocalItems
{
    /// <summary>
    /// Everything an item refers to comes before it: keys, groups from the top down, then the rest. Without the list of tags:
    /// tags are added one by one, because the account folds two lists into one.
    /// </summary>
    internal static IReadOnlyList<VaultItem> For(VaultSnapshot snapshot, ObjectId target) =>
    [
        .. snapshot.Items.Values
            .Where(item => item is not UnknownItem || item.Extras["kind"]?.AsString() != ItemKind.TagList)
            .OrderBy(item => item switch
            {
                KeyItem => 0,
                HostGroup group => 1 + ConfigResolver.Ancestors(group.ParentId, snapshot).Count,
                _ => int.MaxValue,
            })
            .ThenBy(item => item.Metadata.CreatedAt)
            .Select(item => item switch
            {
                // What refers to nothing would not be saved.
                ConnectionItem connection => connection with
                {
                    VaultId = target,
                    ParentId = snapshot.Find<HostGroup>(connection.ParentId)?.Id,
                    KeyId = snapshot.Find<KeyItem>(connection.KeyId)?.Id,
                },
                _ => item with { VaultId = target },
            }),
    ];

    /// <summary>An item in any vault, or a vault the user made.</summary>
    internal static async Task<bool> HasAnyAsync(IVaultRepository local)
    {
        foreach (var vault in await local.GetVaultsAsync())
        {
            if (vault.Kind != VaultKind.Personal || !(await local.GetSnapshotAsync(vault.Id)).Items.IsEmpty)
            {
                return true;
            }
        }

        return false;
    }

    /// <summary>
    /// Under the id it has in the account, with its group and key there. One that went next to another version says so.
    /// </summary>
    internal static VaultItem Place(VaultItem item, MoveJournal.Entry entry)
    {
        var id = entry.IdOf(item.Id);
        var suffix = id == item.Id ? "" : " (from this PC)";
        if (item is ConnectionItem connection)
        {
            item = connection with { ParentId = Move(connection.ParentId), KeyId = Move(connection.KeyId) };
        }

        return item switch
        {
            Host host => host with { Id = id, Label = suffix.Length == 0 ? host.Label : host.DisplayName + suffix },
            HostGroup group => group with { Id = id, Name = group.Name + suffix },
            KeyItem key => key with { Id = id, Label = key.Label + suffix },
            _ => item with { Id = id },
        };

        ItemId? Move(ItemId? reference) => reference is { } known ? entry.IdOf(known) : null;
    }

    /// <summary>
    /// Whether the account has the item as it is here, also when it still refers to what has a copy now. Dates do not count:
    /// they are this PC's own.
    /// </summary>
    internal static bool IsSame(VaultItem item, VaultItem? there, MoveJournal.Entry entry)
    {
        if (there is null)
        {
            return false;
        }

        var placed = Place(item, entry);
        var content = ContentOf(there);
        return placed.Id == there.Id && (ContentOf(item).Equals(content) || ContentOf(placed).Equals(content));
    }

    private static JsonObject ContentOf(VaultItem item) =>
        ItemDocument.Encode(item is KnownHost known ? known with { AddedAt = DateTimeOffset.UnixEpoch } : item);
}
