using System.Globalization;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

/// <summary>A key of the vault, or "no key".</summary>
public sealed record KeyChoice(ItemId? Id, string Title);

/// <summary>A group to put something in, with the groups above it.</summary>
public sealed record GroupChoice(ItemId Id, string Name, string Path);

/// <summary>What hosts and groups have in common: the parent group, and the SSH settings a group hands down.</summary>
public abstract class ConnectionDetailsModel : PanelModel
{
    /// <summary>What a password field shows for a value that is there but not for reading.</summary>
    protected const string HiddenValue = "••••";

    private readonly ItemId _id;
    private string _port = "";
    private string _username = "";

    protected ConnectionDetailsModel(MainModel main, ItemId id)
        : base(main)
    {
        _id = id;
        IsDraft = !main.Snapshot.Items.ContainsKey(id);
    }

    public override ItemId? ItemId => _id;

    /// <summary>Not saved yet: the item is created with the first character of its address or name.</summary>
    public bool IsDraft { get; private set; }

    public bool IsSaved => !IsDraft;

    public override bool Exists => IsDraft || Main.Snapshot.Items.ContainsKey(_id);

    /// <summary>The path of the parent group, as <c>A › B</c>; empty at the top.</summary>
    public string ParentPath => string.Join(" › ", Main.Snapshot.PathTo(Item.ParentId).Select(group => group.Name));

    public bool HasParent => Main.Snapshot.Find<HostGroup>(Item.ParentId) is not null;

    public string PortText
    {
        get => _port.Length > 0 && Item.Port is null ? _port : Item.Port?.ToString(CultureInfo.InvariantCulture) ?? "";
        set
        {
            _port = value.Trim();
            int? port = int.TryParse(_port, NumberStyles.None, CultureInfo.InvariantCulture, out var number)
                && number is >= EffectiveConfig.MinPort and <= EffectiveConfig.MaxPort
                    ? number
                    : null;
            Save(Item with { Port = port });
            RaisePropertyChanged();
            RaisePropertyChanged(nameof(PortError));
        }
    }

    public string PortError =>
        _port.Length > 0 && Item.Port is null ? $"A number from {EffectiveConfig.MinPort} to {EffectiveConfig.MaxPort}" : "";

    public string PortPlaceholder => Inherited(item => item.Port?.ToString(CultureInfo.InvariantCulture))
        ?? EffectiveConfig.DefaultPort.ToString(CultureInfo.InvariantCulture);

    public string Username
    {
        get => Shown(ref _username, Item.Username);
        set
        {
            _username = value;
            Save(Item with { Username = NullIfEmpty(value) });
        }
    }

    public string UsernamePlaceholder => Inherited(item => item.Username.NonBlank()) ?? "Username";

    public string Password
    {
        get => Item.Password ?? "";
        set => Save(Item with { Password = NullIfEmpty(value) });
    }

    public string PasswordPlaceholder => Inherited(item => string.IsNullOrEmpty(item.Password) ? null : HiddenValue) ?? "Password";

    /// <summary>The key set on this item itself.</summary>
    public ItemId? KeyId
    {
        get => Main.Snapshot.HasKey(Item.KeyId) ? Item.KeyId : null;
        set
        {
            if (value != KeyId)
            {
                Save(Item with { KeyId = value });
                Refresh();
            }
        }
    }

    public IReadOnlyList<KeyChoice> Keys =>
    [
        new KeyChoice(null, Inherited(item => Main.Snapshot.Find<KeyItem>(item.KeyId)?.Label) ?? "No key"),
        .. HostQuery.Sorted(Main.Snapshot.Keys, ItemSort.NameAscending).Select(key => new KeyChoice(key.Id, key.Label)),
    ];

    /// <summary>The item as stored, or the draft.</summary>
    protected abstract ConnectionItem Item { get; }

    /// <summary>Groups that can be the parent: never the item itself or a group below it.</summary>
    public IReadOnlyList<GroupChoice> FindGroups(string query)
    {
        var below = Item is HostGroup ? Main.Snapshot.Subtree(_id) : new HashSet<ItemId>();
        var needle = query.NonBlank();
        return
        [
            .. Main.Snapshot.Groups
                .Where(group => !below.Contains(group.Id)
                    && (needle is null || group.Name.Contains(needle, StringComparison.CurrentCultureIgnoreCase)))
                .Select(group => new GroupChoice(
                    group.Id, group.Name, string.Join(" › ", Main.Snapshot.PathTo(group.ParentId).Select(parent => parent.Name))))
                .OrderBy(choice => choice.Name, StringComparer.CurrentCultureIgnoreCase),
        ];
    }

    public void SetParent(ItemId? groupId)
    {
        Save(Item with { ParentId = groupId });
        Refresh();
    }

    /// <summary>Uses the group with this name, or creates it at the top.</summary>
    public async Task SetParentAsync(string name)
    {
        if (name.NonBlank() is not { } wanted)
        {
            return;
        }

        var existing = FindGroups(wanted).FirstOrDefault(choice => choice.Name.Equals(wanted, StringComparison.OrdinalIgnoreCase));
        if ((existing?.Id ?? await Main.CreateGroupAsync(wanted)) is { } group)
        {
            SetParent(group);
        }
    }

    /// <summary>Saves a change. A draft without its first field stays a draft, and forgets the change.</summary>
    protected void Save(ConnectionItem changed)
    {
        ArgumentNullException.ThrowIfNull(changed);
        if (IsDraft && !CanCreate(changed))
        {
            return;
        }

        var wasDraft = IsDraft;
        IsDraft = false; // First: the store's change notification asks for it.
        Main.Store.Update(changed);
        if (wasDraft)
        {
            Main.Selection = _id;
            Refresh();
        }
    }

    protected abstract bool CanCreate(ConnectionItem draft);

    protected static string? NullIfEmpty(string value) => string.IsNullOrEmpty(value) ? null : value;

    /// <summary>The value from the nearest group above that has one: <c>ops (from Production)</c>.</summary>
    private string? Inherited(Func<HostGroup, string?> value)
    {
        foreach (var group in ConfigResolver.Ancestors(Item.ParentId, Main.Snapshot))
        {
            if (value(group) is { } found)
            {
                return $"{found} (from {group.Name})";
            }
        }

        return null;
    }
}
