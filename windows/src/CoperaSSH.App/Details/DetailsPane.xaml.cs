using System.ComponentModel;
using CoperaSSH.App.Controls;
using CoperaSSH.App.Vaults;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace CoperaSSH.App.Details;

/// <summary>The panel at the right: a title, what the model edits as cards, and Connect for a host.</summary>
public sealed partial class DetailsPane : UserControl
{
    private MainModel? _main;
    private PanelModel? _panel;

    public DetailsPane() => InitializeComponent();

    /// <summary>The panel closed with the keyboard focus in it, which now needs another place.</summary>
    internal event EventHandler? FocusLost;

    internal void Attach(MainModel main)
    {
        _main = main;
        main.PropertyChanged += (_, change) =>
        {
            if (change.PropertyName == nameof(MainModel.Panel))
            {
                ShowPanel();
            }
        };
    }

    private void ShowPanel()
    {
        if (_panel is not null)
        {
            _panel.PropertyChanged -= OnPanelChanged;
        }

        _panel = _main!.Panel;
        var hadFocus = HasFocus();
        Visibility = Show.If(_panel is not null);
        if (hadFocus && _panel is null)
        {
            FocusLost?.Invoke(this, EventArgs.Empty);
        }

        Scroller.Content = _panel switch
        {
            HostDetailsModel host => new HostDetailsView(host),
            GroupDetailsModel group => new GroupDetailsView(group),
            KeyDetailsModel key => new KeyDetailsView(key),
            NewKeyModel key => new NewKeyView(key),
            _ => null,
        };
        if (_panel is not null)
        {
            _panel.PropertyChanged += OnPanelChanged;
            BackButton.Visibility = Show.If(_main.CanGoBackInPanel);
            ShowHeader();
            ShowStatus();
        }

        if (Scroller.Content is FrameworkElement view && (hadFocus || _panel is NewKeyModel))
        {
            // The button that opened it may have gone with the panel before.
            view.Loaded += (_, _) =>
            {
                if (FocusManager.FindFirstFocusableElement(view) is Control first)
                {
                    first.Focus(FocusState.Programmatic);
                }
            };
        }
    }

    private bool HasFocus()
    {
        var element = XamlRoot is null ? null : FocusManager.GetFocusedElement(XamlRoot) as DependencyObject;
        while (element is not null && element != this)
        {
            element = VisualTreeHelper.GetParent(element);
        }

        return element is not null;
    }

    private void OnPanelChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (change.PropertyName == nameof(PanelModel.Status))
        {
            ShowStatus();
        }
        else if (string.IsNullOrEmpty(change.PropertyName))
        {
            ShowHeader();
        }
    }

    private void ShowHeader()
    {
        TitleText.Text = _panel!.Title;
        VaultText.Text = $"{_panel.VaultName} vault";
        var isSaved = _panel is ConnectionDetailsModel { IsSaved: true } or KeyDetailsModel;
        MoreButton.Visibility = Show.If(isSaved);
        ConnectButton.Visibility = Show.If(_panel is HostDetailsModel);
        ConnectButton.IsEnabled = isSaved;
    }

    private void ShowStatus()
    {
        var status = _panel!.Status;
        SavingRing.IsActive = status == SaveStatus.Saving;
        SavedIcon.Visibility = Show.If(status == SaveStatus.Saved);
    }

    private void OnBack(object sender, RoutedEventArgs e) => _main!.GoBackInPanel();

    private void OnClose(object sender, RoutedEventArgs e) => _main!.ClosePanel();

    private void OnMore(object sender, RoutedEventArgs e)
    {
        var card = _panel?.ItemId is { } id
            ? _main!.Snapshot.Items.GetValueOrDefault(id) switch
            {
                Host host => CardModel.For(host, _main.Snapshot),
                HostGroup group => CardModel.For(group, _main.Snapshot),
                KeyItem key => CardModel.For(key),
                _ => null,
            }
            : null;
        if (card is not null)
        {
            CardMenus.For(_main!, card).ShowAt(MoreButton);
        }
    }

    private void OnConnect(object sender, RoutedEventArgs e)
    {
        if (_panel is HostDetailsModel host)
        {
            Guarded.Run(host.ConnectAsync);
        }
    }
}
