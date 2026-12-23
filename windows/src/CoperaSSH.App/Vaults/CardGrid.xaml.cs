using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace CoperaSSH.App.Vaults;

/// <summary>
/// The grid of cards with its titled sections. A click selects or opens, a double click or Enter activates, and the menu key
/// or a right click opens the card's menu.
/// </summary>
public sealed partial class CardGrid : UserControl
{
    private const double MinCardWidth = 300;

    /// <summary>A second click this soon after a group opened was meant for the group, not for the card now under the pointer.</summary>
    private static readonly TimeSpan DoubleClickTime = TimeSpan.FromMilliseconds(600);

    private MainModel? _model;
    private DateTimeOffset _navigatedAt;

    public CardGrid() => InitializeComponent();

    internal void Attach(MainModel model)
    {
        _model = model;
        ShowSection();
        model.PropertyChanged += (_, change) =>
        {
            switch (change.PropertyName)
            {
                case nameof(MainModel.Section):
                    ShowSection();
                    break;
                case nameof(MainModel.Layout):
                    FitCards();
                    break;
                case nameof(MainModel.Selection):
                    ShowSelection();
                    break;
            }
        };
    }

    internal void FocusCards() => Cards.Focus(FocusState.Programmatic);

    private void ShowSection()
    {
        Source.Source = _model!.Section switch
        {
            VaultSection.Keychain => _model.KeySections,
            VaultSection.KnownHosts => _model.KnownHostSections,
            _ => _model.HostSections,
        };
        ShowSelection();
    }

    private void ShowSelection()
    {
        var id = _model!.Selection;
        Cards.SelectedItem = id is null ? null : Cards.Items.OfType<CardModel>().FirstOrDefault(card => card.Id == id);
    }

    private void OnSizeChanged(object sender, SizeChangedEventArgs e) => FitCards();

    /// <summary>As many columns as fit, all of the same width.</summary>
    private void FitCards()
    {
        if (Cards.ItemsPanelRoot is ItemsWrapGrid panel && Cards.ActualWidth > 0)
        {
            var room = Math.Max(MinCardWidth, Cards.ActualWidth - Cards.Padding.Left - Cards.Padding.Right);
            var columns = _model?.Layout == CardLayout.List ? 1 : Math.Max(1, Math.Floor(room / MinCardWidth));
            panel.ItemWidth = Math.Floor(room / columns);
        }
    }

    private void OnContainerChanging(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.Item is CardModel card)
        {
            AutomationProperties.SetName(args.ItemContainer, card.AccessibleName);
            if (args.ItemIndex == 0)
            {
                FitCards(); // The panel exists only once there is an item.
            }
        }
    }

    private void OnItemClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is CardModel card)
        {
            if (card.Kind == CardKind.Group)
            {
                _navigatedAt = DateTimeOffset.UtcNow;
            }

            _model?.Click(card);
        }
    }

    private void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (DateTimeOffset.UtcNow - _navigatedAt > DoubleClickTime && CardOf(e.OriginalSource) is { } card)
        {
            _model?.Activate(card);
        }
    }

    private void OnPreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (CardOf(e.OriginalSource) is not { } card || _model is null)
        {
            return;
        }

        switch (e.Key)
        {
            case VirtualKey.Enter:
                e.Handled = true;
                _model.Activate(card);
                break;
            case VirtualKey.F2:
                e.Handled = true;
                _model.OpenDetails(card.Id);
                break;
            case VirtualKey.Delete:
                e.Handled = true;
                Guarded.Run(() => _model.RemoveAsync(card.Id));
                break;
            case VirtualKey.Back when _model.Path.Count > 1:
                e.Handled = true;
                _model.Navigate(_model.Path[^2].GroupId);
                break;
        }
    }

    private void OnContextRequested(UIElement sender, ContextRequestedEventArgs args)
    {
        if (_model is null || CardOf(args.OriginalSource) is not { } card)
        {
            return;
        }

        args.Handled = true;
        var target = (FrameworkElement?)Cards.ContainerFromItem(card) ?? Cards;
        var menu = CardMenus.For(_model, card);
        if (args.TryGetPosition(target, out var position))
        {
            menu.ShowAt(target, position);
        }
        else
        {
            menu.ShowAt(target);
        }
    }

    private void OnEditRequested(object? sender, EventArgs e)
    {
        if (sender is ItemCard { Card: { } card })
        {
            _model?.OpenDetails(card.Id);
        }
    }

    private CardModel? CardOf(object source)
    {
        for (var element = source as DependencyObject; element is not null; element = VisualTreeHelper.GetParent(element))
        {
            if (element is GridViewItem item)
            {
                return Cards.ItemFromContainer(item) as CardModel;
            }
        }

        return null;
    }
}
