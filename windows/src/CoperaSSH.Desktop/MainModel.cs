using System.Collections.ObjectModel;
using System.ComponentModel;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sftp;
using CoperaSSH.Ssh;
using CoperaSSH.Updates;

namespace CoperaSSH.Desktop;

public enum VaultSection
{
    Hosts,
    Keychain,
    KnownHosts,

    /// <summary>People and teams of the vault.</summary>
    Sharing,

    /// <summary>Changes that could not be saved, and items that do not open.</summary>
    Attention,
    Settings,
}

/// <summary>What the grid shows when it has no card.</summary>
public enum EmptyState
{
    None,

    /// <summary>A vault without a host or group: offers to create the first host.</summary>
    NoHosts,
    NoMatches,
    EmptyGroup,
    NoKeys,
    NoKnownHosts,
}

/// <summary>One step of the path above the hosts grid. The last one is where the user is.</summary>
public sealed record Crumb(ItemId? GroupId, string Title);

/// <summary>What the main model works with.</summary>
public sealed record MainServices(
    AccountServices Account, SettingsStore Settings, IDialogs Dialogs, IShell Shell, string KnownHostsPath,
    Func<IKnownHostsStore, ISshTransport> CreateTransport)
{
    /// <summary>The files of this PC.</summary>
    public IFileSystem LocalFiles { get; init; } = new LocalFileSystem();

    /// <summary>The files of a server, once its connection is ready.</summary>
    public Func<ISftpConnection, IFileSystem> OpenFiles { get; init; } = RemoteFileSystem.Open;

    /// <summary><c>null</c> with invented data. The window starts it and ends it.</summary>
    public IUpdateService? Updates { get; init; }
}

/// <summary>
/// State of the main window. Items live in <see cref="VaultStore"/> and tabs in <see cref="SessionTabs"/>; this holds what
/// the user is looking at and what they can do with it. UI thread only.
/// </summary>
public sealed partial class MainModel : ObservableObject, IAsyncDisposable
{
    private readonly RoutingVaultRepository _vaults;
    private readonly CardSection _groupCards = new("Groups");
    private readonly CardSection _hostCards = new("Hosts");
    private readonly CardSection _keyCards = new("Keys");
    private readonly CardSection _knownHostCards = new("Known Hosts");
    private readonly List<PanelModel> _panels = [];
    private VaultSection _section;
    private ItemId? _location;
    private string _search = "";
    private string? _tagFilter;
    private ItemId? _selection;
    private EmptyState _emptyState;
    private IReadOnlyList<Crumb> _path = [];

    public MainModel(MainServices services)
    {
        Services = services;
        _vaults = new RoutingVaultRepository(MemoryLocalVaults.WithPersonal());
        Store = new VaultStore(_vaults, new Vault(ObjectId.NewId(), "Personal", VaultKind.Personal));
        Account = new AccountModel(services.Account, services.Settings, services.Dialogs, services.Shell, _vaults, Store);
        HostSections = [_groupCards, _hostCards];
        KeySections = [_keyCards];
        KnownHostSections = [_knownHostCards];
        Store.PropertyChanged += OnStoreChanged;
        Services.Settings.PropertyChanged += OnSettingsChanged;
        Sessions = new SessionList(this);
        Sftp = new SftpModel(this, Sessions);
        Sharing = new SharingModel(this);
        Updates = new UpdatesModel(services.Updates, services.Settings);
        Account.PropertyChanged += (_, change) =>
        {
            if (change.PropertyName == nameof(AccountModel.Screen) && Account.Screen == AccountScreen.Welcome && Section != VaultSection.Hosts)
            {
                ShowSection(VaultSection.Hosts); // Signed out from Settings: whoever comes next starts at the hosts.
            }
        };
    }

    /// <summary>The search field should take the keyboard.</summary>
    public event EventHandler? SearchFocusRequested;

    public MainServices Services { get; }

    /// <summary>Those the app works with now: of this PC or of the account.</summary>
    public IVaultRepository Repository => _vaults;

    public VaultStore Store { get; }

    public AccountModel Account { get; }

    public SessionTabs Tabs { get; } = new();

    public SessionList Sessions { get; }

    public SftpModel Sftp { get; }

    public SharingModel Sharing { get; }

    public UpdatesModel Updates { get; }

    public VaultSnapshot Snapshot => Store.Snapshot;

    public IReadOnlyList<CardSection> HostSections { get; }

    public IReadOnlyList<CardSection> KeySections { get; }

    public IReadOnlyList<CardSection> KnownHostSections { get; }

    public VaultSection Section
    {
        get => _section;
        private set => SetProperty(ref _section, value);
    }

    /// <summary>The group the hosts grid is inside of; <c>null</c> is "All hosts".</summary>
    public ItemId? Location
    {
        get => _location;
        private set
        {
            SetProperty(ref _location, value);
            RefreshCards();
        }
    }

    public string Search
    {
        get => _search;
        set
        {
            SetProperty(ref _search, value);
            RaisePropertyChanged(nameof(CanSubmitSearch));
            RefreshCards();
        }
    }

    public bool CanSubmitSearch => Search.NonBlank() is not null;

    public string? TagFilter
    {
        get => _tagFilter;
        set
        {
            SetProperty(ref _tagFilter, value);
            RefreshCards();
        }
    }

    public ItemId? Selection
    {
        get => _selection;
        set => SetProperty(ref _selection, value);
    }

    public ItemSort Sort
    {
        get => Services.Settings.Current.Sort;
        set => Services.Settings.Update(settings => settings with { Sort = value });
    }

    public CardLayout Layout
    {
        get => Services.Settings.Current.Layout;
        set => Services.Settings.Update(settings => settings with { Layout = value });
    }

    public EmptyState EmptyState
    {
        get => _emptyState;
        private set => SetProperty(ref _emptyState, value);
    }

    /// <summary>"All hosts" and the groups down to the current one; empty at the top.</summary>
    public IReadOnlyList<Crumb> Path
    {
        get => _path;
        private set => SetProperty(ref _path, value);
    }

    /// <summary>What the panel at the right shows; <c>null</c> when it is closed.</summary>
    public PanelModel? Panel => _panels.Count == 0 ? null : _panels[^1];

    public bool CanGoBackInPanel => _panels.Count > 1;

    public IReadOnlyList<Vault> OtherVaults => [.. Store.Vaults.Where(vault => vault.Id != Store.CurrentVaultId)];

    public async Task StartAsync()
    {
        await Account.StartAsync();
        RefreshCards();
    }

    /// <summary>Writes what the user typed last. Before closing, and before anything that reads the vault.</summary>
    public Task SaveAsync() => Store.FlushAsync();

    /// <summary>Ends the connections too, and waits for them.</summary>
    public async ValueTask DisposeAsync()
    {
        Store.PropertyChanged -= OnStoreChanged;
        Services.Settings.PropertyChanged -= OnSettingsChanged;
        _panels.ForEach(panel => panel.Dispose());
        await Sftp.DisposeAsync();
        await Sessions.DisposeAsync();
        Store.Dispose();
        await Account.DisposeAsync();
    }

    private void OnSettingsChanged(object? sender, PropertyChangedEventArgs change)
    {
        RaisePropertyChanged(nameof(Sort));
        RaisePropertyChanged(nameof(Layout));
        RefreshCards();
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs change)
    {
        switch (change.PropertyName)
        {
            case nameof(VaultStore.Snapshot):
                FollowSnapshot();
                break;
            case nameof(VaultStore.SaveStatuses):
                Panel?.RefreshStatus();
                break;
            case nameof(VaultStore.Vaults):
                RaisePropertyChanged(nameof(OtherVaults));
                break;
        }
    }

    /// <summary>Another device may have removed what is on screen.</summary>
    private void FollowSnapshot()
    {
        RaisePropertyChanged(nameof(Snapshot));
        if (Section == VaultSection.Sharing && !Sharing.IsAvailable)
        {
            Section = VaultSection.Hosts;
        }

        Sharing.FollowVault();
        if (Location is { } location && Snapshot.Find<HostGroup>(location) is null)
        {
            Location = null;
        }

        if (TagFilter is { } tag && !Snapshot.Tags.Contains(tag))
        {
            TagFilter = null;
        }

        if (_panels.Exists(panel => !panel.Exists))
        {
            ClosePanel();
        }

        _panels.ForEach(panel => panel.Refresh());
        RefreshCards();
    }

    private void RefreshCards()
    {
        var listing = HostQuery.Listing(Snapshot, Location, Search, TagFilter, Sort);
        Show(_groupCards, listing.Groups.Select(group => CardModel.For(group, Snapshot)));
        Show(_hostCards, listing.Hosts.Select(host => CardModel.For(host, Snapshot)));
        Show(_keyCards, HostQuery.Sorted(Snapshot.Keys, Sort).Select(CardModel.For));
        Show(_knownHostCards, HostQuery.Sorted(Snapshot.KnownHosts, Sort).Select(CardModel.For));
        Path = Location is null
            ? []
            : [new Crumb(null, "All hosts"), .. listing.Breadcrumb.Select(group => new Crumb(group.Id, group.Name))];
        EmptyState = FindEmptyState();

        static void Show(CardSection section, IEnumerable<CardModel> cards) =>
            CollectionSync.Update(section, [.. cards], card => card.Id);
    }

    private EmptyState FindEmptyState() => Section switch
    {
        VaultSection.Hosts when _groupCards.Count + _hostCards.Count > 0 => EmptyState.None,
        VaultSection.Hosts when !Snapshot.Hosts.Any() && !Snapshot.Groups.Any() => EmptyState.NoHosts,
        VaultSection.Hosts when Search.NonBlank() is not null || TagFilter is not null => EmptyState.NoMatches,
        VaultSection.Hosts => EmptyState.EmptyGroup,
        VaultSection.Keychain when _keyCards.Count == 0 => EmptyState.NoKeys,
        VaultSection.KnownHosts when _knownHostCards.Count == 0 => EmptyState.NoKnownHosts,
        _ => EmptyState.None,
    };
}
