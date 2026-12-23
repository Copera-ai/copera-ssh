using System.ComponentModel;
using CoperaSSH.App.Account;
using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.Sync;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Sharing;

/// <summary>What waits for a decision: changes that could not be saved, and items that do not open.</summary>
public sealed partial class AttentionView : UserControl
{
    private readonly StackPanel _content = new() { Spacing = 16 };
    private readonly HashSet<OrphanId> _replacing = [];
    private SharingModel? _model;

    public AttentionView() => Content = new ScrollViewer
    {
        Content = new Grid { Padding = new Thickness(24), ColumnDefinitions = { new ColumnDefinition { MaxWidth = 720 } }, Children = { _content } },
    };

    internal void Attach(SharingModel model)
    {
        _model = model;
        model.PropertyChanged += OnModelChanged;
    }

    private void OnModelChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (change.PropertyName is nameof(SharingModel.Held) or nameof(SharingModel.Unreadable) or nameof(SharingModel.Error)
            && Visibility == Visibility.Visible)
        {
            PageParts.Redraw(this, Draw);
        }
    }

    internal void Draw()
    {
        var model = _model!;
        _content.Children.Clear();
        _content.Children.Add(PageParts.Title("Needs attention"));
        if (model.Error is { } error)
        {
            _content.Children.Add(new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Error, Message = error });
        }

        if (!model.NeedsAttention)
        {
            _content.Children.Add(GateParts.Text("Nothing is waiting for you.", "BodyTextBlockStyle"));
        }

        foreach (var held in model.Held)
        {
            _content.Children.Add(HeldCard(model, held));
        }

        foreach (var items in model.Unreadable)
        {
            _content.Children.Add(UnreadableCard(model, items));
        }
    }

    private StackPanel HeldCard(SharingModel model, OrphanedChanges held)
    {
        var card = PageParts.Card($"Unsaved changes: {held.Vault.Name}", GateParts.Text(SharingText.Explain(held), "BodyTextBlockStyle"));
        var send = PageParts.Action(
            held.Changes.Any(change => change.Reason == OrphanReason.EarlierAccess) ? $"Send to {held.Vault.Name}" : "Try again",
            $"Send the changes to {held.Vault.Name}", () => Guarded.Run(() => model.SendAsync(held, [.. _replacing])), isPrimary: true);
        foreach (var change in held.Changes)
        {
            var title = SharingText.TitleOf(change.Item);
            card.Children.Add(PageParts.Row(
                GlyphOf(change.Item), title, SharingText.Describe(change),
                PageParts.Action("Discard…", $"Discard the change to {title}", () => Guarded.Run(() => model.DiscardAsync(held, change)))));
            if (change.HasChangedSince && held.CanSend)
            {
                var replace = new CheckBox { Content = "Replace the version that is in the vault now", IsChecked = _replacing.Contains(change.Id) };
                AutomationProperties.SetName(replace, $"Replace the current version of {title}");
                replace.Click += (_, _) =>
                {
                    _ = replace.IsChecked == true ? _replacing.Add(change.Id) : _replacing.Remove(change.Id);
                    ShowSend();
                };
                card.Children.Add(replace);
            }
        }

        List<UIElement> buttons = [];
        if (held.CanSend)
        {
            ShowSend();
            buttons.Add(send);
        }

        var destinations = model.DestinationsFor(held);
        if (destinations.Count > 0 && held.Items.Any())
        {
            var menu = new MenuFlyout();
            foreach (var vault in destinations)
            {
                var item = new MenuFlyoutItem { Text = vault.Name };
                item.Click += (_, _) => Guarded.Run(() => model.CopyAsync(held, vault));
                menu.Items.Add(item);
            }

            var copy = new DropDownButton { Content = "Copy to", Flyout = menu };
            AutomationProperties.SetName(copy, $"Copy the changes for {held.Vault.Name} to another vault");
            buttons.Add(copy);
        }

        buttons.Add(PageParts.Action("Discard all…", $"Discard all changes for {held.Vault.Name}", () => Guarded.Run(() => model.DiscardAsync(held))));
        card.Children.Add(PageParts.Buttons(buttons));
        return card;

        void ShowSend() => send.IsEnabled = held.Changes.Any(change => !change.HasChangedSince || _replacing.Contains(change.Id));
    }

    private static StackPanel UnreadableCard(SharingModel model, UnreadableItems items)
    {
        var card = PageParts.Card(
            $"Items that can't be read: {items.Vault.Name}",
            GateParts.Text(
                $"Their current version does not open on this PC. Nothing changes until you choose. If a newer version of {AppBrand.Name} is available, "
                + "update first.", "BodyTextBlockStyle"));
        foreach (var item in items.Items)
        {
            var title = SharingText.TitleOf(item.LastReadable);
            List<UIElement> actions = [PageParts.Action("Delete…", $"Delete {title}", () => Guarded.Run(() => model.DeleteAsync(items, item)))];
            if (item.LastReadable is not null)
            {
                actions.Insert(0, PageParts.Action("Restore…", $"Restore {title}", () => Guarded.Run(() => model.RestoreAsync(items, item))));
            }

            card.Children.Add(PageParts.Row(
                GlyphOf(item.LastReadable), title, item.LastReadable is null ? "No earlier version on this PC" : "An earlier version is on this PC", actions));
        }

        return card;
    }

    private static string GlyphOf(VaultItem? item) => item switch
    {
        Host => Glyphs.Host,
        HostGroup => Glyphs.Group,
        KeyItem => Glyphs.Key,
        KnownHost => Glyphs.Fingerprint,
        _ => Glyphs.Warning,
    };
}
