using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

// Opening session tabs.
public sealed partial class MainModel
{
    /// <summary>Double click or Connect: a new tab, in the connecting state.</summary>
    /// <param name="tab">A New-tab page to turn into the session, instead of opening another tab.</param>
    public void Connect(ItemId hostId, Guid? tab = null)
    {
        if (Snapshot.Find<Host>(hostId) is { } host)
        {
            OpenTarget(new SessionTarget.SavedHost(host.VaultId, host.Id), host.DisplayName, tab);
        }
    }

    /// <summary>Every host anywhere below a group, by name.</summary>
    public void ConnectGroup(ItemId groupId)
    {
        foreach (var host in Snapshot.HostsBelow(groupId).OrderBy(host => host.DisplayName, StringComparer.CurrentCultureIgnoreCase).ToList())
        {
            Connect(host.Id);
        }
    }

    /// <summary>Connects to what was typed (<c>ssh user@host -p 2222</c>). False when it is not an address.</summary>
    public bool QuickConnect(string text, Guid? tab = null)
    {
        if (QuickConnectTarget.Parse(text) is not { } target)
        {
            return false;
        }

        OpenTarget(new SessionTarget.QuickConnect(target), target.Title, tab);
        return true;
    }

    /// <summary>Enter in the search field: the only host found, or else the text as an address.</summary>
    public void SubmitSearch()
    {
        if (Search.NonBlank() is not { } text)
        {
            return;
        }

        var isCommand = text.Contains('@', StringComparison.Ordinal) || text.StartsWith("ssh ", StringComparison.Ordinal);
        if (_hostCards.Count == 1 && !isCommand)
        {
            Connect(_hostCards[0].Id);
        }
        else if (QuickConnect(text))
        {
            Search = "";
        }
    }

    /// <summary>From a connection that failed: the host's details, in its vault.</summary>
    public async Task EditHostAsync(SessionTarget.SavedHost target)
    {
        ArgumentNullException.ThrowIfNull(target);
        Tabs.Selection = TabSelection.Vaults;
        if (target.VaultId != Store.CurrentVaultId)
        {
            await SwitchVaultAsync(target.VaultId);
        }

        ShowSection(VaultSection.Hosts);
        if (Snapshot.Find<Host>(target.HostId) is not null)
        {
            OpenDetails(target.HostId);
        }
    }

    public void CloseTab(Guid id) => Tabs.Close(id);

    public void DuplicateTab(Guid id) => Tabs.Duplicate(id);

    public async Task RenameTabAsync(Guid id)
    {
        if (Tabs.Find(id) is { IsNewTabPage: false } tab
            && await Services.Dialogs.AskTextAsync("Rename tab", "Title", tab.DisplayTitle, "Rename") is { } title)
        {
            Tabs.Rename(id, title);
        }
    }

    internal void OpenTarget(SessionTarget target, string title, Guid? tab)
    {
        if (tab is { } page)
        {
            Tabs.Replace(page, target, title);
        }
        else
        {
            Tabs.Open(target, title);
        }
    }
}
