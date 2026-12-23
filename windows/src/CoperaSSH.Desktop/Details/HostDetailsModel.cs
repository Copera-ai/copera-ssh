using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

/// <summary>Host details: address, label, group, tags, SSH settings and terminal.</summary>
public sealed class HostDetailsModel : ConnectionDetailsModel
{
    private readonly ItemId _id;
    private readonly ItemId? _draftParent;
    private string _address = "";
    private string _label = "";
    private string _comment = "";
    private string _startupCommand = "";

    /// <param name="parent">Where a new host goes; an existing one knows its own.</param>
    public HostDetailsModel(MainModel main, ItemId id, ItemId? parent)
        : base(main, id)
    {
        _id = id;
        _draftParent = parent;
    }

    public override string Title => IsDraft ? "New Host" : "Host Details";

    public string Address
    {
        get => Shown(ref _address, Host.Address);
        set
        {
            _address = value;
            Save(Host with { Address = value });
        }
    }

    public string Label
    {
        get => Shown(ref _label, Host.Label);
        set
        {
            _label = value;
            Save(Host with { Label = NullIfEmpty(value) });
        }
    }

    public string Comment
    {
        get => Shown(ref _comment, Host.Comment);
        set
        {
            _comment = value;
            Save(Host with { Comment = NullIfEmpty(value) });
        }
    }

    public string StartupCommand
    {
        get => Shown(ref _startupCommand, Host.StartupCommand);
        set
        {
            _startupCommand = value;
            Save(Host with { StartupCommand = NullIfEmpty(value) });
        }
    }

    public IReadOnlyList<string> Tags => Host.Tags;

    /// <summary>The theme of its terminal. The default one is stored as "not set".</summary>
    public TerminalTheme Theme
    {
        get => TerminalTheme.Named(Host.TerminalTheme);
        set
        {
            if (value is not null && value.Id != Theme.Id)
            {
                Save(Host with { TerminalTheme = value.Id == TerminalTheme.DefaultId ? null : value.Id });
                RaisePropertyChanged();
            }
        }
    }

    protected override ConnectionItem Item => Host;

    private Host Host => Main.Snapshot.Find<Host>(_id)
        ?? new Host { Id = _id, VaultId = Main.Store.CurrentVaultId, Address = "", ParentId = _draftParent };

    public IReadOnlyList<string> FindTags(string query) =>
    [
        .. Main.Snapshot.Tags.Where(tag => !Host.Tags.Contains(tag)
            && (query.NonBlank() is not { } needle || tag.Contains(needle, StringComparison.CurrentCultureIgnoreCase))),
    ];

    public void AddTag(string tag)
    {
        if (tag.NonBlank() is { } value && !Host.Tags.Contains(value))
        {
            Save(Host with { Tags = [.. Host.Tags, value] });
            RaisePropertyChanged(nameof(Tags));
        }
    }

    public void RemoveTag(string tag)
    {
        Save(Host with { Tags = [.. Host.Tags.Where(current => current != tag)] });
        RaisePropertyChanged(nameof(Tags));
    }

    public async Task ConnectAsync()
    {
        await Main.SaveAsync();
        Main.Connect(_id);
    }

    protected override bool CanCreate(ConnectionItem draft) => draft is Host host && host.Address.NonBlank() is not null;
}
