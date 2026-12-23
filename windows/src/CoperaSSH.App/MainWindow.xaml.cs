using System.ComponentModel;
using System.Diagnostics.CodeAnalysis;
using CoperaSSH.App.Account;
using CoperaSSH.App.Controls;
using CoperaSSH.App.Sftp;
using CoperaSSH.App.Shell;
using CoperaSSH.App.Vaults;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.Ssh;
using CoperaSSH.Updates;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace CoperaSSH.App;

/// <summary>The one window: tabs in the title bar and the page of the selected one below.</summary>
[SuppressMessage("Design", "CA1001", Justification = "The model is disposed of when the window closes.")]
public sealed partial class MainWindow : Window
{
    private readonly LaunchOptions _options;
    private readonly AppPaths _paths;
    private readonly MainModel _model;
    private readonly UpdateService? _updates;
    private readonly DialogHost _dialogs;
    private readonly AccountGate _gate;
    private readonly VaultsView _vaultsView;
    private readonly SftpView _sftpView;
    private readonly TabViewItem _vaultsTab;
    private readonly TabViewItem _sftpTab;
    private bool _isShowingTabs;

    internal MainWindow(LaunchOptions options, AppPaths paths, AccountServices account)
    {
        (_options, _paths) = (options, paths);
        InitializeComponent();
        _dialogs = new DialogHost(Root);
        Title = AppBrand.Name;
        var settings = new SettingsStore(paths.Settings);
        _updates = options.IsDemo ? null : CreateUpdates();
        var services = new MainServices(
            account, settings, _dialogs, new DesktopShell(AppWindow), options.KnownHostsFile ?? KnownHostsFile.DefaultPath,
            knownHosts => new SshTransport(knownHosts));
        _model = new MainModel(services with { Updates = _updates });
        _vaultsView = new VaultsView(_model);
        _sftpView = new SftpView(_model);
        _gate = new AccountGate(_model.Account);
        _vaultsTab = HomeTab("Vaults", Glyphs.Vault);
        _sftpTab = HomeTab("SFTP", Glyphs.Folder);
        PrepareWindow();
        AddShortcuts();
        KeepKeyboardInTerminal();
        _model.Tabs.PropertyChanged += OnTabsChanged;
        _model.Sessions.Changed += (_, _) => ShowTabs();
        settings.PropertyChanged += (_, _) => ApplyTheme();
        ApplyTheme();
        Root.ActualThemeChanged += (_, _) => ShowTabs();
        ShowTabs();
        AddAccount();
    }

    public async Task StartAsync()
    {
        try
        {
            await _model.StartAsync();
        }
        finally
        {
            _updates?.Start(); // Also when the start failed: an update may be what repairs it.
        }
    }

    // Tabs

    private TabViewItem HomeTab(string title, string glyph)
    {
        var tab = new TabViewItem { Header = title, IsClosable = false, IconSource = new FontIconSource { Glyph = glyph } };
        AutomationProperties.SetName(tab, title);
        TabStrip.TabItems.Add(tab);
        return tab;
    }

    private void OnTabsChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (change.PropertyName is nameof(SessionTabs.Tabs) or nameof(SessionTabs.Selection))
        {
            ShowTabs();
        }
    }

    private void ShowTabs()
    {
        _isShowingTabs = true;
        const int HomeTabs = 2;
        var tabs = _model.Tabs.Tabs;
        for (var index = TabStrip.TabItems.Count - 1; index >= HomeTabs; index--)
        {
            if (_model.Tabs.Find((Guid)((TabViewItem)TabStrip.TabItems[index]).Tag) is null)
            {
                TabStrip.TabItems.RemoveAt(index);
            }
        }

        for (var index = 0; index < tabs.Count; index++)
        {
            var place = index + HomeTabs;
            if (place == TabStrip.TabItems.Count || (Guid)((TabViewItem)TabStrip.TabItems[place]).Tag != tabs[index].Id)
            {
                TabStrip.TabItems.Insert(place, SessionTabItem.Create(_model, tabs[index]));
            }

            SessionTabItem.Update((TabViewItem)TabStrip.TabItems[place], tabs[index], TabStrip);
        }

        var selection = _model.Tabs.Selection;
        TabStrip.SelectedItem = selection.Kind switch
        {
            TabKind.Vaults => _vaultsTab,
            TabKind.Sftp => _sftpTab,
            _ => TabStrip.TabItems.OfType<TabViewItem>().FirstOrDefault(tab => tab.Tag is Guid id && id == selection.SessionId),
        };
        _isShowingTabs = false;
        ShowPage(selection);
    }

    private void OnTabSelected(object sender, SelectionChangedEventArgs e)
    {
        if (_isShowingTabs || TabStrip.SelectedItem is not TabViewItem tab)
        {
            return;
        }

        _model.Tabs.Selection = tab == _vaultsTab ? TabSelection.Vaults
            : tab == _sftpTab ? TabSelection.Sftp
            : TabSelection.Session((Guid)tab.Tag);
    }

    private void OnAddTab(TabView sender, object args) => _model.Tabs.OpenNewTabPage();

    private void OnTabCloseRequested(TabView sender, TabViewTabCloseRequestedEventArgs args)
    {
        if (args.Tab.Tag is Guid id)
        {
            _model.CloseTab(id);
        }
    }

    private void ShowIcon()
    {
        var path = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        AppWindow.SetIcon(path);
        AppIcon.Source = new BitmapImage(new Uri(path)) { DecodePixelWidth = 32 };
    }
}
