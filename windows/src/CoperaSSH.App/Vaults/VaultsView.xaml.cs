using System.ComponentModel;
using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace CoperaSSH.App.Vaults;

/// <summary>The Vaults tab: sections at the left, search and cards, and the panel with an item's details at the right.</summary>
public sealed partial class VaultsView : UserControl
{
    internal VaultsView(MainModel model)
    {
        Model = model;
        InitializeComponent();
        Cards.Attach(model);
        Details.Attach(model);
        Details.FocusLost += (_, _) => Cards.FocusCards();
        SettingsPage.Attach(model);
        AttachSharing();
        FreshMenu.Attach(menu => VaultButton.Flyout = menu, menu => VaultMenu.Build(Model, menu));
        FreshMenu.Attach(menu => (LayoutButton.Flyout, menu.Placement) = (menu, FlyoutPlacementMode.BottomEdgeAlignedRight), menu => LayoutMenu(Model, menu));
        FreshMenu.Attach(menu => (SortButton.Flyout, menu.Placement) = (menu, FlyoutPlacementMode.BottomEdgeAlignedRight), menu => SortMenu(Model, menu));
        TagButton.Flyout = TagFilter.Create(model);
        model.PropertyChanged += OnModelChanged;
        model.Store.PropertyChanged += OnStoreChanged;
        model.SearchFocusRequested += (_, _) => FocusSearch();
        ShowSection();
        ShowVault();
        ShowPath();
        ShowLayout();
        ShowEmptyState();
    }

    public MainModel Model { get; }

    /// <summary>The search field, with its text selected.</summary>
    internal void FocusSearch() => DispatcherQueue.TryEnqueue(() =>
    {
        SearchBox.Focus(FocusState.Programmatic);
        SearchBox.SelectAll();
    });

    private static RadioMenuFlyoutItem Choice<T>(string text, string group, T value, T current, Action<T> choose)
    {
        var item = new RadioMenuFlyoutItem { Text = text, GroupName = group, IsChecked = EqualityComparer<T>.Default.Equals(value, current) };
        item.Click += (_, _) => choose(value);
        return item;
    }

    private static void LayoutMenu(MainModel model, MenuFlyout menu)
    {
        menu.Items.Add(Choice("Grid", "Layout", CardLayout.Grid, model.Layout, value => model.Layout = value));
        menu.Items.Add(Choice("List", "Layout", CardLayout.List, model.Layout, value => model.Layout = value));
    }

    private static void SortMenu(MainModel model, MenuFlyout menu)
    {
        foreach (var sort in Enum.GetValues<ItemSort>())
        {
            menu.Items.Add(Choice(HostQuery.TitleOf(sort), "Sort", sort, model.Sort, value => model.Sort = value));
        }
    }

    private void OnModelChanged(object? sender, PropertyChangedEventArgs change)
    {
        switch (change.PropertyName)
        {
            case nameof(MainModel.Section):
                ShowSection();
                break;
            case nameof(MainModel.Snapshot):
                ShowVault();
                break;
            case nameof(MainModel.Path):
                ShowPath();
                break;
            case nameof(MainModel.Layout):
                ShowLayout();
                break;
            case nameof(MainModel.TagFilter):
                ShowTagFilter();
                break;
            case nameof(MainModel.EmptyState):
                ShowEmptyState();
                break;
        }
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (change.PropertyName == nameof(VaultStore.LastError))
        {
            ErrorBar.Message = Model.Store.LastError ?? ErrorBar.Message; // Kept while the bar closes.
            ErrorBar.IsOpen = Model.Store.LastError is not null;
        }
    }

    private void ShowSection()
    {
        var section = Model.Section;
        Navigation.SelectedItem = section switch
        {
            VaultSection.Keychain => KeychainItem,
            VaultSection.KnownHosts => KnownHostsItem,
            VaultSection.Settings => SettingsItem,
            VaultSection.Sharing => SharingItem,
            VaultSection.Attention => AttentionItem,
            _ => HostsItem,
        };
        SettingsPage.Visibility = Show.If(section == VaultSection.Settings);
        if (section == VaultSection.Settings)
        {
            SettingsPage.OnShown();
        }

        ItemsPage.Visibility = Show.If(section is VaultSection.Hosts or VaultSection.Keychain or VaultSection.KnownHosts);
        ShowSharingPages(section);
        SearchRow.Visibility = NewHostButton.Visibility = TagButton.Visibility = Show.If(section == VaultSection.Hosts);
        NewKeyButton.Visibility = Show.If(section == VaultSection.Keychain);
        ImportButton.Visibility = Show.If(section == VaultSection.KnownHosts);
        ShowPath();
    }

    private void ShowVault()
    {
        VaultName.Text = Model.Snapshot.Vault.Name;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(VaultButton, $"Vault: {Model.Snapshot.Vault.Name}");
        ShowSync();
    }

    private void ShowPath()
    {
        PathBar.ItemsSource = Model.Path;
        PathBar.Visibility = Show.If(Model.Path.Count > 0 && Model.Section == VaultSection.Hosts);
    }

    private void ShowLayout() => LayoutIcon.Glyph = Model.Layout == CardLayout.List ? Glyphs.List : Glyphs.Grid;

    private void ShowTagFilter()
    {
        TagIcon.Style = Model.TagFilter is null ? null : (Style)Application.Current.Resources["AccentIconStyle"];

        ToolTipService.SetToolTip(TagButton, Model.TagFilter is { } tag ? $"Showing tag “{tag}”" : "Filter by tag");
    }

    private void ShowEmptyState()
    {
        var state = Model.EmptyState;
        (EmptyIcon.Glyph, EmptyTitle.Text, EmptyText.Text) = state switch
        {
            EmptyState.NoHosts => (Glyphs.Host, "Create host", "Save connection details as a host and connect with a double click."),
            EmptyState.NoMatches => (Glyphs.Search, "No matches", "No host matches the search or tag filter."),
            EmptyState.EmptyGroup => (Glyphs.Group, "Add hosts to this group", "Hosts in a group share its SSH settings. Set a host's parent group to put it here."),
            EmptyState.NoKeys => (Glyphs.Key, "Add credentials", "Keep private keys in the vault and use them on any host."),
            EmptyState.NoKnownHosts => (Glyphs.Fingerprint, "No known hosts yet", "Host keys you trust while connecting are kept here."),
            _ => ("", "", ""),
        };
        Empty.Visibility = Show.If(state != EmptyState.None);
        Cards.Visibility = Show.If(state == EmptyState.None);
        FirstHost.Visibility = Show.If(state == EmptyState.NoHosts);
        FirstKeyButton.Visibility = Show.If(state == EmptyState.NoKeys);
    }

    private void OnSectionSelected(NavigationView sender, NavigationViewSelectionChangedEventArgs args)
    {
        var item = args.SelectedItem as NavigationViewItem;
        VaultSection? section = item == HostsItem ? VaultSection.Hosts
            : item == KeychainItem ? VaultSection.Keychain
            : item == KnownHostsItem ? VaultSection.KnownHosts
            : item == SettingsItem ? VaultSection.Settings
            : item == SharingItem ? VaultSection.Sharing
            : item == AttentionItem ? VaultSection.Attention
            : null;
        if (section is { } chosen && chosen != Model.Section)
        {
            Model.ShowSection(chosen);
        }
    }

    private void OnSearchKeyDown(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Enter:
                e.Handled = true;
                Model.SubmitSearch();
                break;
            case VirtualKey.Escape:
                e.Handled = true;
                Model.Search = "";
                break;
            case VirtualKey.Down:
                e.Handled = true;
                Cards.FocusCards();
                break;
        }
    }

    private void OnSearchConnect(object sender, RoutedEventArgs e) => Model.SubmitSearch();

    private void OnNewHost(SplitButton sender, SplitButtonClickEventArgs args) => Model.StartNewHost();

    private void OnNewGroup(object sender, RoutedEventArgs e) => Model.StartNewGroup();

    private void OnNewKey(SplitButton sender, SplitButtonClickEventArgs args) => Model.StartNewKey();

    private void OnFirstKey(object sender, RoutedEventArgs e) => Model.StartNewKey();

    private void OnImportKey(object sender, RoutedEventArgs e) => Model.StartNewKey(NewKeyMode.Import);

    private void OnGenerateKey(object sender, RoutedEventArgs e) => Model.StartNewKey(NewKeyMode.Generate);

    private void OnImportKnownHosts(object sender, RoutedEventArgs e) => Guarded.Run(Model.ImportKnownHostsAsync);

    private void OnErrorClosed(InfoBar sender, object args) => Model.Store.LastError = null;

    private void OnCrumbClicked(BreadcrumbBar sender, BreadcrumbBarItemClickedEventArgs args) => Model.Navigate(((Crumb)args.Item).GroupId);

    private void OnFirstAddressChanged(object sender, TextChangedEventArgs e) =>
        FirstHostButton.IsEnabled = FirstAddress.Text.NonBlank() is not null;

    private void OnFirstAddressKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            e.Handled = true;
            CreateFirstHost();
        }
    }

    private void OnCreateFirstHost(object sender, RoutedEventArgs e) => CreateFirstHost();

    private void CreateFirstHost() => Guarded.Run(async () =>
    {
        var address = FirstAddress.Text;
        FirstAddress.Text = "";
        await Model.CreateHostAsync(address);
    });
}
