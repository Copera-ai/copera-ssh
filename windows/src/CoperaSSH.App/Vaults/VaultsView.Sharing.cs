using CoperaSSH.App.Account;
using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.Sync;

namespace CoperaSSH.App.Vaults;

// What the account adds: the pages about sharing, the state of the sync, and the notices above the items.
public sealed partial class VaultsView
{
    private void AttachSharing()
    {
        SharingPage.Attach(Model.Sharing);
        AttentionPage.Attach(Model.Sharing);
        HeldBar.ActionButton = GateParts.BarButton("Review", () => Model.ShowSection(VaultSection.Attention));
        RequestBar.ActionButton = GateParts.BarButton("Compare codes", () =>
        {
            if (Model.Sharing.Requests.Count > 0)
            {
                Model.Sharing.Open(Model.Sharing.Requests[0]);
            }
        });
        Model.Sharing.Changed += (_, _) => ShowSync();
        Model.Sharing.PropertyChanged += (_, change) =>
        {
            switch (change.PropertyName)
            {
                case nameof(SharingModel.Requests):
                    RequestBar.Message = Model.Sharing.Requests is [var request, ..]
                        ? $"{request.InitiatorName} wants to compare security codes with you in {request.VaultName}."
                        : RequestBar.Message; // Kept while the bar closes.
                    RequestBar.IsOpen = Model.Sharing.Requests.Count > 0;
                    break;
                case nameof(SharingModel.NeedsAttention):
                    ShowAttention();
                    break;
                case nameof(SharingModel.Held) or nameof(SharingModel.Unreadable):
                    ShowSync();
                    break;
            }
        };
        Model.Account.PropertyChanged += (_, change) =>
        {
            if (change.PropertyName is nameof(AccountModel.IsReady) or nameof(AccountModel.MoveProblem))
            {
                ShowSync();
            }
        };
    }

    private void ShowSharingPages(VaultSection section)
    {
        SharingPage.Visibility = Show.If(section == VaultSection.Sharing);
        AttentionPage.Visibility = Show.If(section == VaultSection.Attention);
        if (section == VaultSection.Sharing)
        {
            SharingPage.Draw();
        }
        else if (section == VaultSection.Attention)
        {
            AttentionPage.Draw();
        }

        ShowAttention(); // Its entry goes once nothing waits and the page is left.
    }

    private void ShowAttention()
    {
        var (held, unreadable) = (Model.Sharing.Held.Sum(changes => changes.Changes.Count), Model.Sharing.Unreadable.Sum(items => items.Items.Count));
        AttentionItem.Visibility = Show.If(Model.Sharing.NeedsAttention || Model.Section == VaultSection.Attention);
        HeldBar.IsOpen = Model.Sharing.NeedsAttention;
        HeldBar.Message = held == 1 ? "1 change could not be saved to its vault."
            : held > 1 ? $"{held} changes could not be saved to their vaults."
            : unreadable > 0 ? "Some items can't be read on this PC."
            : HeldBar.Message;
    }

    private void ShowSync()
    {
        var text = Model.Sharing.DescribeSync(Model.Snapshot.Vault.Id);
        if (SyncText.Text != text)
        {
            SyncText.Text = text; // Set only when it changes: a screen reader says it.
        }

        SyncIcon.Glyph = Model.Account.StatusOf(Model.Snapshot.Vault.Id) switch
        {
            null => Model.Account.IsReady ? Glyphs.Sync : Glyphs.Host,
            { Phase.Kind: VaultPhaseKind.Syncing or VaultPhaseKind.Rotating } => Glyphs.Sync,
            { Phase.Kind: VaultPhaseKind.Offline } => Glyphs.Offline,
            { IsFullySynced: true } when !Model.Sharing.NeedsAttention && Model.Account.MoveProblem is null => Glyphs.Cloud,
            _ => Glyphs.Warning,
        };
        SharingItem.Visibility = Show.If(Model.Sharing.IsAvailable);
        ShowState();
    }

    /// <summary>Why the vault cannot be changed, or shows nothing.</summary>
    private void ShowState()
    {
        var name = Model.Snapshot.Vault.Name;
        var text = Model.Account.StatusOf(Model.Snapshot.Vault.Id) switch
        {
            { Phase.Kind: VaultPhaseKind.WaitingForAccess } => $"You get access to {name} when an owner or manager opens {AppBrand.Name}.",
            { Phase.Kind: VaultPhaseKind.WaitingForKey } =>
                $"The keys of {name} changed. You see its last items until an owner or manager opens {AppBrand.Name}.",
            { Phase.Kind: VaultPhaseKind.GranterKeyChanged } =>
                $"The person who gave you the key of {name} has another security key than before. Talk to them, then look at Sharing.",
            { Phase.Kind: VaultPhaseKind.KeyRolledBack } => $"The server sent an older key for {name}, so the vault can't be changed.",
            { IsReadOnly: true, Phase.Kind: VaultPhaseKind.Synced } => $"You can only view {name}.",
            _ => null,
        };
        StateBar.Message = text ?? StateBar.Message;
        StateBar.IsOpen = text is not null;
        var canAdd = Model.Account.StatusOf(Model.Snapshot.Vault.Id) is not { IsReadOnly: true };
        (NewHostButton.IsEnabled, NewKeyButton.IsEnabled, ImportButton.IsEnabled) = (canAdd, canAdd, canAdd);
        (FirstAddress.IsEnabled, FirstKeyButton.IsEnabled) = (canAdd, canAdd);
    }
}
