using CoperaSSH.App.Controls;
using CoperaSSH.App.Vaults;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App;

/// <summary>A session's tab in the title bar: its icon says how the connection is, and its menu what can be done.</summary>
internal static class SessionTabItem
{
    public static TabViewItem Create(MainModel model, SessionTab tab)
    {
        var item = new TabViewItem { Tag = tab.Id };
        FreshMenu.Attach(menu => item.ContextFlyout = menu, menu =>
        {
            var isPage = model.Tabs.Find(tab.Id)?.IsNewTabPage ?? true;
            if (!isPage)
            {
                menu.Items.Add(CardMenus.Item("Duplicate", Glyphs.Copy, () => model.DuplicateTab(tab.Id)));
                menu.Items.Add(CardMenus.Item("Rename…", Glyphs.Rename, () => Guarded.Run(() => model.RenameTabAsync(tab.Id))));
                menu.Items.Add(new MenuFlyoutSeparator());
            }

            menu.Items.Add(CardMenus.Item("Close", Glyphs.Close, () => model.CloseTab(tab.Id)));
        });
        return item;
    }

    /// <param name="window">Something already in the window: a new tab does not know its theme yet.</param>
    public static void Update(TabViewItem item, SessionTab tab, FrameworkElement window)
    {
        var (glyph, brush, state) = tab.IsNewTabPage
            ? (Glyphs.Add, null, "")
            : tab.State switch
            {
                SessionState.Connecting => (Glyphs.Sync, "StatusBusyBrush", ", connecting"),
                SessionState.Connected => (Glyphs.Terminal, null, ""),
                SessionState.Disconnected => (Glyphs.Warning, "StatusWarningBrush", ", disconnected"),
                _ => (Glyphs.Warning, "StatusErrorBrush", ", failed"),
            };
        item.Header = tab.DisplayTitle;
        var icon = new FontIconSource { Glyph = glyph };
        if (brush is not null && ThemeBrush.For(window, brush) is { } color)
        {
            icon.Foreground = color;
        }

        item.IconSource = icon;
        AutomationProperties.SetName(item, tab.DisplayTitle + state);
        ToolTipService.SetToolTip(item, tab.DisplayTitle);
    }
}
