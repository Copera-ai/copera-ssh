using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Vaults;

/// <summary>The menus of the cards and of the panel. Built when they open, so they always show the vaults of the moment.</summary>
internal static class CardMenus
{
    public static MenuFlyout For(MainModel model, CardModel card)
    {
        var menu = new MenuFlyout();
        switch (card.Kind)
        {
            case CardKind.Host:
                menu.Items.Add(Item("Connect", Glyphs.Connect, () => model.Connect(card.Id)));
                menu.Items.Add(Item("Connect with SFTP", Glyphs.Folder, () => Guarded.Run(() => model.Sftp.OpenHostAsync(card.Id))));
                menu.Items.Add(Item("Edit host details", Glyphs.Edit, () => model.OpenDetails(card.Id)));
                AddTransfers(menu, model, card.Id);
                menu.Items.Add(Item("Duplicate", Glyphs.Copy, () => Guarded.Run(() => model.DuplicateAsync(card.Id))));
                break;
            case CardKind.Group:
                var count = model.Snapshot.HostsBelow(card.Id).Count();
                var connect = Item(count == 1 ? "Connect to 1 host" : $"Connect to {count} hosts", Glyphs.Connect, () => model.ConnectGroup(card.Id));
                connect.IsEnabled = count > 0;
                menu.Items.Add(connect);
                menu.Items.Add(Item("Edit group details", Glyphs.Edit, () => model.OpenDetails(card.Id)));
                menu.Items.Add(Item("New group inside", Glyphs.Add, () => model.StartNewGroup(card.Id)));
                AddTransfers(menu, model, card.Id);
                break;
            case CardKind.Key:
                menu.Items.Add(Item("Edit", Glyphs.Edit, () => model.OpenDetails(card.Id)));
                AddTransfers(menu, model, card.Id);
                break;
            case CardKind.KnownHost:
                menu.Items.Add(Transfer("Move to", Glyphs.Move, model, card.Id, TransferMode.Move));
                break;
        }

        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Item("Remove", Glyphs.Delete, () => Guarded.Run(() => model.RemoveAsync(card.Id))));
        return menu;
    }

    public static MenuFlyoutItem Item(string text, string? glyph, Action action)
    {
        var item = new MenuFlyoutItem { Text = text };
        if (glyph is not null)
        {
            item.Icon = new FontIcon { Glyph = glyph };
        }

        item.Click += (_, _) => action();
        return item;
    }

    private static void AddTransfers(MenuFlyout menu, MainModel model, ItemId id)
    {
        menu.Items.Add(Transfer("Move to", Glyphs.Move, model, id, TransferMode.Move));
        menu.Items.Add(Transfer("Copy to", Glyphs.Copy, model, id, TransferMode.Copy));
    }

    private static MenuFlyoutSubItem Transfer(string text, string glyph, MainModel model, ItemId id, TransferMode mode)
    {
        var others = model.OtherVaults;
        var menu = new MenuFlyoutSubItem { Text = text, Icon = new FontIcon { Glyph = glyph }, IsEnabled = others.Count > 0 };
        foreach (var vault in others)
        {
            menu.Items.Add(Item(vault.Name, null, () => Guarded.Run(() => model.TransferAsync(id, vault, mode))));
        }

        return menu;
    }
}
