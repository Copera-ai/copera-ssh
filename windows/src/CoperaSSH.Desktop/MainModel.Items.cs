using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

// Creating, removing and moving items, and the vaults of this computer.
public sealed partial class MainModel
{
    /// <summary>The empty vault's field: saves the host, then opens it in the panel.</summary>
    public async Task CreateHostAsync(string address)
    {
        if (address.NonBlank() is not { } value)
        {
            return;
        }

        var host = new Host { VaultId = Store.CurrentVaultId, Address = value, ParentId = Location };
        await Store.SaveAsync(host);
        OpenDetails(host.Id);
    }

    public async Task<ItemId?> CreateGroupAsync(string name)
    {
        if (name.NonBlank() is not { } value)
        {
            return null;
        }

        var group = new HostGroup { VaultId = Store.CurrentVaultId, Name = value };
        await Store.SaveAsync(group);
        return group.Id;
    }

    public async Task DuplicateAsync(ItemId id)
    {
        if (await Store.DuplicateAsync(id) is { } copy)
        {
            Selection = copy;
            if (Panel is not null)
            {
                OpenDetails(copy);
            }
        }
    }

    public async Task RemoveAsync(ItemId id)
    {
        ConfirmRequest? request = Snapshot.Items.GetValueOrDefault(id) switch
        {
            Host host => new ConfirmRequest("Remove a host", "You are going to remove this host:", "Remove")
            {
                Item = CardModel.For(host, Snapshot),
            },
            HostGroup group => new ConfirmRequest(
                "Remove a group", "You are going to remove this group and its sub-groups. Hosts inside move up one level.", "Remove")
            {
                Item = CardModel.For(group, Snapshot),
            },
            KeyItem key => new ConfirmRequest(
                "Remove a key", "Hosts and groups that use this key will ask for another way to sign in.", "Remove")
            {
                Item = CardModel.For(key),
            },
            KnownHost knownHost => new ConfirmRequest(
                "Remove a known host", "You will be asked to check its fingerprint again the next time you connect.", "Remove")
            {
                Item = CardModel.For(knownHost),
            },
            _ => null,
        };
        if (request is not null
            && await Services.Dialogs.AskAsync(request with { IsDestructive = true }) == DialogChoice.Primary)
        {
            Leave(id);
            await Store.RemoveAsync([id]);
        }
    }

    /// <summary>Moves or copies an item to another vault, asking first whether the keys it uses go along (docs/E2E.md §10).</summary>
    public async Task TransferAsync(ItemId id, Vault vault, TransferMode mode)
    {
        ArgumentNullException.ThrowIfNull(vault);
        var verb = mode == TransferMode.Move ? "Move" : "Copy";
        var audience = AudienceNote(vault);
        var keys = KeyReferencePolicy.DropKeys;
        if (Store.ReferencesKeys([id]))
        {
            var message = $"This uses a key from the keychain. Also copy the key to {vault.Name}? {audience}".TrimEnd();
            switch (await Services.Dialogs.AskAsync(
                new ConfirmRequest($"{verb} to {vault.Name}", message, "Copy key too") { SecondaryAction = "Without key" }))
            {
                case DialogChoice.Primary:
                    keys = KeyReferencePolicy.CopyKeys;
                    break;
                case DialogChoice.Secondary:
                    break;
                default:
                    return;
            }
        }
        else if (audience.Length > 0
            && await Services.Dialogs.AskAsync(new ConfirmRequest($"{verb} to {vault.Name}", audience, verb)) != DialogChoice.Primary)
        {
            return;
        }

        if (mode == TransferMode.Move)
        {
            Leave(id);
        }

        await Store.TransferAsync([id], vault.Id, mode, keys);
    }

    public async Task RenameTagAsync(string tag)
    {
        if (await Services.Dialogs.AskTextAsync("Rename tag", "Name", tag, "Rename") is not { } name)
        {
            return;
        }

        var wasFiltering = TagFilter == tag;
        await Store.RenameTagAsync(tag, name);
        if (wasFiltering)
        {
            TagFilter = name.NonBlank() ?? tag;
        }
    }

    public async Task DeleteTagAsync(string tag)
    {
        var request = new ConfirmRequest("Remove tag", $"Are you sure you want to delete tag “{tag}”? It is removed from every host.", "Remove")
        {
            IsDestructive = true,
        };
        if (await Services.Dialogs.AskAsync(request) == DialogChoice.Primary)
        {
            await Store.DeleteTagAsync(tag);
        }
    }

    // Vaults of this computer

    public async Task AddLocalVaultAsync()
    {
        if (await Services.Dialogs.AskTextAsync("New vault", "Name", "", "Create") is not { } name)
        {
            return;
        }

        var vault = new Vault(ObjectId.NewId(), name.Trim(), VaultKind.Shared);
        if (await TryAsync(() => Account.Local!.AddVaultAsync(vault)))
        {
            await Store.ReloadAsync();
            await SwitchVaultAsync(vault.Id);
        }
    }

    public async Task RenameLocalVaultAsync(Vault vault)
    {
        ArgumentNullException.ThrowIfNull(vault);
        if (await Services.Dialogs.AskTextAsync("Rename vault", "Name", vault.Name, "Rename") is { } name
            && await TryAsync(() => Account.Local!.RenameVaultAsync(vault.Id, name.Trim())))
        {
            await Store.ReloadAsync();
        }
    }

    public async Task DeleteLocalVaultAsync(Vault vault)
    {
        ArgumentNullException.ThrowIfNull(vault);
        var request = new ConfirmRequest(
            "Delete vault",
            $"{vault.Name} and every host, group and key in it will be deleted from this PC. This cannot be undone.",
            "Delete")
        { IsDestructive = true };
        if (vault.Kind == VaultKind.Personal || await Services.Dialogs.AskAsync(request) != DialogChoice.Primary)
        {
            return;
        }

        if (vault.Id == Store.CurrentVaultId)
        {
            await SwitchVaultAsync(Store.Vaults.First(other => other.Kind == VaultKind.Personal).Id);
        }

        if (await TryAsync(() => Account.Local!.DeleteVaultAsync(vault.Id)))
        {
            await Store.ReloadAsync();
        }
    }

    /// <summary>Known Hosts › Import: reads the file only now, and saves nothing before the user has seen the list.</summary>
    public async Task ImportKnownHostsAsync()
    {
        const string Title = "Import known hosts";
        var vault = Store.CurrentVaultId;
        KnownHostsParseResult result;
        try
        {
            result = KnownHostsFile.Parse(await File.ReadAllTextAsync(Services.KnownHostsPath));
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            var reason = exception is FileNotFoundException or DirectoryNotFoundException
                ? $"There is no {KnownHostsFile.DisplayPath(Services.KnownHostsPath)} file on this PC."
                : $"{KnownHostsFile.DisplayPath(Services.KnownHostsPath)} could not be read.";
            await Services.Dialogs.AskAsync(new ConfirmRequest(Title, reason, "OK") { HasCancel = false });
            return;
        }

        var added = KnownHostsFile.NewEntries(result.Entries, Snapshot.KnownHosts);
        var message = KnownHostsFile.Describe(KnownHostsFile.DisplayPath(Services.KnownHostsPath), result, added);
        if (added.Count == 0)
        {
            await Services.Dialogs.AskAsync(new ConfirmRequest(Title, message, "OK") { HasCancel = false });
            return;
        }

        var action = added.Count == 1 ? "Import 1 host" : $"Import {added.Count} hosts";
        if (await Services.Dialogs.AskAsync(new ConfirmRequest(Title, message, action)) == DialogChoice.Primary)
        {
            foreach (var entry in added)
            {
                await Store.SaveAsync(entry.ToItem(vault));
            }
        }
    }

    /// <summary>Who will see what is moved to a vault.</summary>
    private string AudienceNote(Vault vault) => Account.Repository?.GetInfo(vault.Id) switch
    {
        { Kind: Api.ApiVaultKind.Shared, MemberCount: > 1 and var count } =>
            $"{SharingText.People(count - 1)} besides you can see everything in {vault.Name}, passwords and keys included.",
        _ => "", // Nobody else.
    };

    /// <summary>Steps out of an item that is about to go away.</summary>
    private void Leave(ItemId id)
    {
        if (_panels.Exists(panel => panel.ItemId == id))
        {
            ClosePanel();
        }

        if (Location is { } location && Snapshot.Subtree(id).Contains(location))
        {
            Location = null;
        }

        if (Selection == id)
        {
            Selection = null;
        }
    }

    private async Task<bool> TryAsync(Func<Task> work)
    {
        try
        {
            await work();
            return true;
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            Store.LastError = exception.Message;
            return false;
        }
    }
}
