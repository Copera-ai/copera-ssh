using CoperaSSH.Core;

namespace CoperaSSH.Desktop;

// Leaving the app.
public sealed partial class MainModel
{
    /// <summary>Asks before closing would stop a copy half way, or end several connections at once. One connection closes like its tab.</summary>
    public Task<bool> ConfirmCloseAsync() => ConfirmAsync($"Close {AppBrand.Name}?", "Close", quietConnections: 1);

    /// <summary>
    /// "Restart to update": asks before ending even one connection, since the user did not ask to close it, and saves. False
    /// keeps the app open, and nothing is installed.
    /// </summary>
    public async Task<bool> PrepareToUpdateAsync() =>
        await ConfirmAsync($"Restart {AppBrand.Name} to update?", "Restart", quietConnections: 0) && await SaveLastAsync();

    /// <summary>The last save before the app goes. False when something could not be saved; the reason is on screen.</summary>
    public async Task<bool> SaveLastAsync()
    {
        Store.LastError = null;
        await SaveAsync();
        return Store.LastError is null;
    }

    private async Task<bool> ConfirmAsync(string title, string action, int quietConnections)
    {
        var copies = Sftp.Transfers.ActiveCount;
        var connections = Tabs.Tabs.Count(tab => !tab.IsNewTabPage && tab.State == SessionState.Connected);
        if (copies == 0 && connections <= quietConnections)
        {
            return true;
        }

        List<string> ends = [];
        if (copies > 0)
        {
            ends.Add($"{AccountText.Count(copies, "transfer")} will stop before the end");
        }

        if (connections > 0)
        {
            ends.Add($"{AccountText.Count(connections, "connection")} will close");
        }

        var request = new ConfirmRequest(title, string.Join(", and ", ends) + ".", action) { IsDestructive = true };
        return await Services.Dialogs.AskAsync(request) == DialogChoice.Primary;
    }
}
