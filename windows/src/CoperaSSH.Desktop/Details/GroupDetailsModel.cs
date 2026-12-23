using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

/// <summary>Group details: name, parent, and optional SSH settings for everything inside.</summary>
public sealed class GroupDetailsModel : ConnectionDetailsModel
{
    private readonly ItemId _id;
    private readonly ItemId? _draftParent;
    private string _name = "";
    private bool _wantsDefaults;

    /// <param name="parent">Where a new group goes; an existing one knows its own.</param>
    public GroupDetailsModel(MainModel main, ItemId id, ItemId? parent)
        : base(main, id)
    {
        _id = id;
        _draftParent = parent;
    }

    public override string Title => IsDraft ? "New Group" : "Group Details";

    public string Name
    {
        get => Shown(ref _name, Group.Name);
        set
        {
            _name = value;
            Save(Group with { Name = value });
        }
    }

    /// <summary>The SSH settings are there, or the user asked for them.</summary>
    public bool ShowsDefaults => _wantsDefaults || Group.HasSshDefaults;

    protected override ConnectionItem Item => Group;

    private HostGroup Group => Main.Snapshot.Find<HostGroup>(_id)
        ?? new HostGroup { Id = _id, VaultId = Main.Store.CurrentVaultId, Name = "", ParentId = _draftParent };

    public void AddDefaults()
    {
        _wantsDefaults = true;
        RaisePropertyChanged(nameof(ShowsDefaults));
    }

    protected override bool CanCreate(ConnectionItem draft) => draft is HostGroup group && group.Name.NonBlank() is not null;
}
