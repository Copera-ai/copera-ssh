using System.Globalization;
using CoperaSSH.Core;
using CoperaSSH.Terminal;

namespace CoperaSSH.Desktop;

/// <summary>
/// The keyboard shortcuts of the window, by name: <c>ctrl+shift+tab</c>. One table for the window and for the terminal page,
/// which keeps the keyboard to itself and has to hand these over.
/// </summary>
public static class AppCommands
{
    public static IReadOnlyList<string> Shortcuts { get; } =
    [
        .. TerminalShortcuts.Defaults,
        "ctrl+t", "ctrl+w", "ctrl+n", "ctrl+k",
        .. Enumerable.Range(1, 9).Select(number => $"ctrl+{number}"),
    ];

    /// <summary>False when the shortcut has nothing to do, such as closing a home tab.</summary>
    public static bool Run(MainModel main, string shortcut)
    {
        ArgumentNullException.ThrowIfNull(main);
        ArgumentNullException.ThrowIfNull(shortcut);
        if (main.Account.Screen != AccountScreen.None && shortcut != TerminalShortcuts.FullScreen)
        {
            return false; // The app is behind the account screens.
        }

        switch (shortcut)
        {
            case "ctrl+t" or TerminalShortcuts.NewTab:
                main.Tabs.OpenNewTabPage();
                return true;
            case "ctrl+w" or TerminalShortcuts.CloseTab when main.Tabs.SelectedTab is { } tab:
                main.CloseTab(tab.Id);
                return true;
            case "ctrl+n":
                main.StartNewHost();
                return true;
            case "ctrl+k":
                main.FocusSearch();
                return true;
            case TerminalShortcuts.Settings:
                main.ShowSection(VaultSection.Settings);
                return true;
            case TerminalShortcuts.NextTab:
                Step(main.Tabs, 1);
                return true;
            case TerminalShortcuts.PreviousTab:
                Step(main.Tabs, -1);
                return true;
            case TerminalShortcuts.FullScreen:
                main.Services.Shell.ToggleFullScreen();
                return true;
            case TerminalShortcuts.Clear when main.Tabs.SelectedTab is { } tab && main.Sessions.Find(tab.Id) is { } session:
                session.Terminal.Clear();
                return true;
            case [.., '+', >= '1' and <= '9' and var digit]:
                main.Tabs.Select(int.Parse([digit], CultureInfo.InvariantCulture));
                return true;
            default:
                return false;
        }
    }

    /// <summary>The next tab to the right, or to the left, going round at the ends.</summary>
    private static void Step(SessionTabs tabs, int step)
    {
        List<TabSelection> all = [TabSelection.Vaults, TabSelection.Sftp, .. tabs.Tabs.Select(tab => TabSelection.Session(tab.Id))];
        tabs.Selection = all[(all.IndexOf(tabs.Selection) + step + all.Count) % all.Count];
    }
}
