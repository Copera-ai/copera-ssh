using CoperaSSH.Crypto;

namespace CoperaSSH.Core;

/// <summary>What happens to key references when items cross vaults (docs/E2E.md §10).</summary>
public enum KeyReferencePolicy
{
    /// <summary>Copy each referenced key into the destination (new id) and rewrite <c>KeyId</c>.</summary>
    CopyKeys,

    /// <summary>Remove <c>KeyId</c> from the transferred items.</summary>
    DropKeys,
}

public enum TransferMode
{
    Copy,

    /// <summary>
    /// Copy, then delete the source. Never atomic across vaults: the destination is written first, so a failure leaves a
    /// duplicate, never a loss.
    /// </summary>
    Move,
}

/// <summary>A copy or move of items between vaults, or a copy inside one vault. Groups carry their whole subtree.</summary>
public sealed record TransferRequest(IReadOnlyList<ItemId> Ids, ObjectId Source, ObjectId Destination, TransferMode Mode = TransferMode.Copy)
{
    /// <summary>Group in the destination that receives the top items; <c>null</c> is the root.</summary>
    public ItemId? DestinationParent { get; init; }

    public KeyReferencePolicy Keys { get; init; } = KeyReferencePolicy.CopyKeys;
}

/// <param name="Target">The destination with the new items. Commit it first.</param>
/// <param name="Source">The source without the moved items; <c>null</c> for a copy.</param>
/// <param name="IdMap">Old id to new id for every item written, copied keys included.</param>
public sealed record TransferResult(VaultSnapshot Target, VaultSnapshot? Source, IReadOnlyDictionary<ItemId, ItemId> IdMap);

/// <summary>The id rewriting of a transfer, pure: the repository commits the result.</summary>
public sealed class VaultTransfer
{
    /// <summary>References to other hosts of the source vault: meaningless in another vault.</summary>
    private const string JumpHostsField = "jumpHostIds";

    private readonly TransferRequest _request;
    private readonly VaultSnapshot _source;
    private readonly Dictionary<ItemId, ItemId> _idMap = [];
    private readonly List<KeyItem> _copiedKeys = [];

    private VaultTransfer(TransferRequest request, VaultSnapshot source)
    {
        _request = request;
        _source = source;
    }

    private bool SameVault => _request.Source == _request.Destination;

    /// <summary><c>null</c> for a move inside one vault: there is nothing to do.</summary>
    /// <exception cref="VaultRepositoryException">An item or the destination group does not exist.</exception>
    public static TransferResult? Plan(TransferRequest request, VaultSnapshot source, VaultSnapshot target)
    {
        ArgumentNullException.ThrowIfNull(request);
        ArgumentNullException.ThrowIfNull(source);
        ArgumentNullException.ThrowIfNull(target);
        var transfer = new VaultTransfer(request, source);
        if (transfer.SameVault && request.Mode == TransferMode.Move)
        {
            return null;
        }

        if (request.DestinationParent is { } parent && target.Find<HostGroup>(parent) is null)
        {
            throw new VaultRepositoryException(VaultRepositoryError.InvalidReference, parent);
        }

        var items = transfer.Expand();
        VaultItem[] rewritten = [.. items.Select(transfer.Rewrite)];
        target = transfer._copiedKeys.Concat(rewritten).Aggregate(target, (snapshot, item) => snapshot.Put(item));
        // Groups last: removing one first would move its hosts up instead of leaving them to be removed.
        var remaining = request.Mode == TransferMode.Move
            ? source.Remove(items.OrderBy(item => item is HostGroup).Select(item => item.Id))
            : null;
        return new TransferResult(target, remaining, transfer._idMap);
    }

    /// <summary>The items to write, each once, with its new id reserved.</summary>
    private List<VaultItem> Expand()
    {
        Dictionary<ItemId, VaultItem> result = [];
        foreach (var id in _request.Ids)
        {
            var item = _source.Items.GetValueOrDefault(id) ?? throw new VaultRepositoryException(VaultRepositoryError.ItemNotFound, id);
            result.TryAdd(id, item);
            if (item is HostGroup)
            {
                var tree = _source.Subtree(id);
                foreach (var child in _source.Groups.Where(group => tree.Contains(group.Id)).Concat<VaultItem>(_source.HostsBelow(id)))
                {
                    result.TryAdd(child.Id, child);
                }
            }
        }

        foreach (var id in result.Keys)
        {
            _idMap[id] = ItemId.NewId();
        }

        return [.. result.Values];
    }

    private VaultItem Rewrite(VaultItem item)
    {
        var copy = item with { Id = _idMap[item.Id], VaultId = _request.Destination, Metadata = ItemMetadata.Now() };
        if (copy is not ConnectionItem connection)
        {
            return copy;
        }

        // Inside the transferred tree the parent is transferred too; a top item lands under the destination group.
        ItemId? newParent = connection.ParentId is { } parent && _idMap.TryGetValue(parent, out var mapped) ? mapped : null;
        return connection with
        {
            ParentId = newParent ?? _request.DestinationParent,
            KeyId = SameVault ? connection.KeyId : MapKey(connection, isTop: newParent is null),
            Extras = SameVault ? connection.Extras : connection.Extras.With(JumpHostsField, null),
        };
    }

    /// <summary>
    /// A key that is part of the transfer maps to its new id; any other is copied or dropped per the policy. A top item that
    /// only inherited a key from a group left behind gets that key explicitly, so it still connects the same way.
    /// </summary>
    private ItemId? MapKey(ConnectionItem item, bool isTop)
    {
        var inherited = isTop
            ? ConfigResolver.Ancestors(item.ParentId, _source).FirstOrDefault(group => _source.HasKey(group.KeyId))?.KeyId
            : null;
        if ((_source.Find<KeyItem>(item.KeyId) ?? _source.Find<KeyItem>(inherited)) is not { } key)
        {
            return null;
        }

        if (_idMap.TryGetValue(key.Id, out var mapped))
        {
            return mapped;
        }

        if (_request.Keys == KeyReferencePolicy.DropKeys)
        {
            return null;
        }

        var copy = key with { Id = ItemId.NewId(), VaultId = _request.Destination, Metadata = ItemMetadata.Now() };
        _idMap[key.Id] = copy.Id;
        _copiedKeys.Add(copy);
        return copy.Id;
    }
}
