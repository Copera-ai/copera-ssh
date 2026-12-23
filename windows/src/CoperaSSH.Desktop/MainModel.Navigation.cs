using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

// Sections, groups, vaults, and the panel at the right.
public sealed partial class MainModel
{
    public void ShowSection(VaultSection section)
    {
        Tabs.Selection = TabSelection.Vaults;
        if (Section == section)
        {
            return;
        }

        Section = section;
        if (section == VaultSection.Sharing)
        {
            _ = Sharing.LoadAsync();
        }

        ClosePanel();
        Selection = null;
        RefreshCards();
    }

    /// <summary>Opens a group in the grid. A panel that is open follows.</summary>
    public void Navigate(ItemId? group)
    {
        Search = "";
        Location = group;
        if (Panel is null)
        {
            return;
        }

        if (group is { } id)
        {
            OpenDetails(id);
        }
        else if (Panel is GroupDetailsModel)
        {
            ClosePanel();
        }
    }

    /// <summary>A single click: a group opens in the grid; anything else shows in the panel, if that is open.</summary>
    public void Click(CardModel card)
    {
        ArgumentNullException.ThrowIfNull(card);
        if (card.Kind == CardKind.Group)
        {
            Navigate(card.Id);
            return;
        }

        Selection = card.Id;
        if (Panel is not null)
        {
            OpenDetails(card.Id);
        }
    }

    /// <summary>A double click or Enter: connects to a host, opens a group, edits a key.</summary>
    public void Activate(CardModel card)
    {
        ArgumentNullException.ThrowIfNull(card);
        switch (card.Kind)
        {
            case CardKind.Group:
                Navigate(card.Id);
                break;
            case CardKind.Host:
                Connect(card.Id);
                break;
            case CardKind.Key:
                OpenDetails(card.Id);
                break;
        }
    }

    /// <summary>Shows an item in the panel. A known host has no details.</summary>
    public void OpenDetails(ItemId id)
    {
        PanelModel? panel = Snapshot.Items.GetValueOrDefault(id) switch
        {
            Host => new HostDetailsModel(this, id, parent: null),
            HostGroup => new GroupDetailsModel(this, id, parent: null),
            KeyItem => new KeyDetailsModel(this, id),
            _ => null,
        };
        if (panel is null || Panel?.ItemId == id)
        {
            panel?.Dispose();
            return;
        }

        ShowPanel(panel);
        Selection = id;
    }

    public void StartNewHost()
    {
        ShowSection(VaultSection.Hosts);
        ShowPanel(new HostDetailsModel(this, ItemId.NewId(), Location));
        Selection = null;
    }

    /// <param name="parent">Where to put it; by default the group on screen.</param>
    public void StartNewGroup(ItemId? parent = null)
    {
        ShowSection(VaultSection.Hosts);
        ShowPanel(new GroupDetailsModel(this, ItemId.NewId(), parent ?? Location));
        Selection = null;
    }

    public void StartNewKey(NewKeyMode mode = NewKeyMode.Paste)
    {
        ShowSection(VaultSection.Keychain);
        ShowPanel(new NewKeyModel(this, OpenDetails) { Mode = mode });
        Selection = null;
    }

    /// <summary>A new key for the host or group being edited: a back arrow returns there, and so does saving.</summary>
    public void StartNewKeyFor(ConnectionDetailsModel details)
    {
        _panels.Add(new NewKeyModel(this, id =>
        {
            GoBackInPanel();
            details.KeyId = id;
        }));
        PanelChanged();
    }

    public void GoBackInPanel()
    {
        if (CanGoBackInPanel)
        {
            _panels[^1].Dispose();
            _panels.RemoveAt(_panels.Count - 1);
            PanelChanged();
        }
    }

    public void ClosePanel()
    {
        if (_panels.Count > 0)
        {
            ShowPanel(null);
        }

        _ = Store.FlushAsync();
    }

    public void FocusSearch()
    {
        ShowSection(VaultSection.Hosts);
        SearchFocusRequested?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>From the vault menu: a page that is not about a vault makes room for its hosts.</summary>
    public async Task ChooseVaultAsync(ObjectId vaultId)
    {
        await SwitchVaultAsync(vaultId);
        if (Section is VaultSection.Settings or VaultSection.Attention)
        {
            ShowSection(VaultSection.Hosts);
        }
    }

    public async Task SwitchVaultAsync(ObjectId vaultId)
    {
        if (vaultId == Store.CurrentVaultId)
        {
            return;
        }

        ClosePanel();
        Selection = null;
        TagFilter = null;
        Search = "";
        Location = null;
        await Store.SwitchVaultAsync(vaultId);
        RaisePropertyChanged(nameof(OtherVaults));
    }

    private void ShowPanel(PanelModel? panel)
    {
        _panels.ForEach(old => old.Dispose());
        _panels.Clear();
        if (panel is not null)
        {
            _panels.Add(panel);
        }

        PanelChanged();
    }

    private void PanelChanged()
    {
        RaisePropertyChanged(nameof(CanGoBackInPanel));
        RaisePropertyChanged(nameof(Panel));
    }
}
