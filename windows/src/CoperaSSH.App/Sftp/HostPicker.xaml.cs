using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace CoperaSSH.App.Sftp;

/// <summary>What a pane can show: this PC and the hosts of the vault on screen.</summary>
public sealed partial class HostPicker : UserControl
{
    private readonly SftpModel _sftp;
    private readonly SftpPane _pane;
    private IReadOnlyList<CardModel> _hosts = [];

    internal HostPicker(SftpModel sftp, SftpPane pane)
    {
        (_sftp, _pane) = (sftp, pane);
        InitializeComponent();
        Hosts.ContainerContentChanging += (_, e) =>
        {
            if (e.Item is CardModel card)
            {
                AutomationProperties.SetName(e.ItemContainer, card.AccessibleName);
            }
        };
        Loaded += (_, _) => TakeFocus();
        ShowHosts();
    }

    internal void TakeFocus() => SearchBox.Focus(FocusState.Programmatic);

    private void ShowHosts()
    {
        _hosts = _sftp.FindHosts(SearchBox.Text);
        Hosts.ItemsSource = _hosts;
        EmptyText.Text = _hosts.Count > 0 ? "" : SearchBox.Text.NonBlank() is null ? "This vault has no hosts yet" : "No matches";
    }

    private void Pick(CardModel card) => Guarded.Run(() => _sftp.PickAsync(_pane, card.Id));

    private void OnTyped(object sender, TextChangedEventArgs e) => ShowHosts();

    private void OnClicked(object sender, ItemClickEventArgs e) => Pick((CardModel)e.ClickedItem);

    private void OnLocal(object sender, RoutedEventArgs e) => Guarded.Run(_pane.OpenLocalAsync);

    private void OnClose(object sender, RoutedEventArgs e) => _pane.IsPicking = false;

    private void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Escape)
        {
            e.Handled = true;
            _pane.IsPicking = false;
        }
    }

    private void OnSearchKeyDown(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Enter when _hosts.Count > 0 && SearchBox.Text.NonBlank() is not null:
                e.Handled = true;
                Pick(_hosts[0]);
                break;
            case VirtualKey.Down when _hosts.Count > 0:
                e.Handled = true;
                (Hosts.ContainerFromIndex(0) as Control ?? Hosts).Focus(FocusState.Keyboard);
                break;
        }
    }
}
