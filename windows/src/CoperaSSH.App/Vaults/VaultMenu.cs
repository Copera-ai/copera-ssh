using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Vaults;

/// <summary>The vault switcher: the vaults, then what can be done with them.</summary>
internal static class VaultMenu
{
    public static void Build(MainModel model, MenuFlyout menu)
    {
        var current = model.Snapshot.Vault;
        foreach (var vault in model.Store.Vaults)
        {
            var people = model.Account.Repository?.GetInfo(vault.Id) is { MemberCount: > 1 and var count } ? $" · {SharingText.People(count)}" : "";
            var item = new RadioMenuFlyoutItem { Text = vault.Name + people, GroupName = "Vaults", IsChecked = vault.Id == current.Id };
            item.Click += (_, _) => Guarded.Run(() => model.ChooseVaultAsync(vault.Id));

            menu.Items.Add(item);
        }

        menu.Items.Add(new MenuFlyoutSeparator());
        if (model.Account.IsReady)
        {
            menu.Items.Add(CardMenus.Item("New shared vault…", null, () => Guarded.Run(model.Sharing.CreateVaultAsync)));
            menu.Items.Add(CardMenus.Item("Sync now", null, () => Guarded.Run(model.Account.SyncAsync)));
            return;
        }

        menu.Items.Add(CardMenus.Item("New vault…", null, () => Guarded.Run(model.AddLocalVaultAsync)));
        if (current.Kind != VaultKind.Personal)
        {
            menu.Items.Add(CardMenus.Item($"Rename “{current.Name}”…", null, () => Guarded.Run(() => model.RenameLocalVaultAsync(current))));
            menu.Items.Add(CardMenus.Item($"Delete “{current.Name}”…", null, () => Guarded.Run(() => model.DeleteLocalVaultAsync(current))));
        }

        if (model.Account.HasAccounts)
        {
            menu.Items.Add(new MenuFlyoutSeparator());
            menu.Items.Add(CardMenus.Item("Sign in to sync and share…", null, () => Guarded.Run(model.Account.OfferSignInAsync)));
        }
    }
}
