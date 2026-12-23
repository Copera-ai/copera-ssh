using CoperaSSH.App.Controls;
using CoperaSSH.App.Vaults;
using CoperaSSH.Desktop;
using CoperaSSH.Sftp;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Sftp;

/// <summary>The menus of a pane.</summary>
internal static class FileMenus
{
    /// <summary>The Actions menu.</summary>
    public static BrowserAction[] Everything { get; } = Enum.GetValues<BrowserAction>();

    public static BrowserAction[] OfRow { get; } =
    [
        BrowserAction.Open, BrowserAction.CopyToTarget, BrowserAction.Rename, BrowserAction.Delete, BrowserAction.Refresh,
        BrowserAction.NewFolder, BrowserAction.EditPermissions,
    ];

    /// <summary>On the empty part of the list.</summary>
    public static BrowserAction[] OfFolder { get; } =
        [BrowserAction.Refresh, BrowserAction.NewFolder, BrowserAction.ToggleHiddenFiles, BrowserAction.SelectAll];

    public static MenuFlyoutItem Item(string text, string glyph, Action action) => CardMenus.Item(text, glyph, action);

    public static void Fill(MenuFlyout menu, SftpModel sftp, SftpPane pane, BrowserAction[] actions)
    {
        var showsHidden = pane.Browser?.ShowHidden ?? false;
        foreach (var action in actions.Where(action => action != BrowserAction.EditPermissions || pane.Browser is { FileSystem.HasPermissions: true }))
        {
            if (action == BrowserAction.Close)
            {
                menu.Items.Add(new MenuFlyoutSeparator());
            }

            var item = Item(FileText.TitleOf(action, showsHidden), GlyphOf(action, showsHidden), () => Guarded.Run(() => sftp.RunAsync(pane, action)));
            item.IsEnabled = sftp.IsEnabled(pane, action);
            item.KeyboardAcceleratorTextOverride = KeyOf(action);
            menu.Items.Add(item);
        }
    }

    private static string KeyOf(BrowserAction action) => action switch
    {
        BrowserAction.Open => "Enter",
        BrowserAction.Rename => "F2",
        BrowserAction.Delete => "Delete",
        BrowserAction.Refresh => "F5",
        BrowserAction.NewFolder => "Ctrl+Shift+N",
        BrowserAction.ToggleHiddenFiles => "Ctrl+H",
        BrowserAction.SelectAll => "Ctrl+A",
        _ => "",
    };

    private static string GlyphOf(BrowserAction action, bool showsHidden) => action switch
    {
        BrowserAction.Open => Glyphs.Open,
        BrowserAction.CopyToTarget => Glyphs.CopyAcross,
        BrowserAction.Rename => Glyphs.Rename,
        BrowserAction.Delete => Glyphs.Delete,
        BrowserAction.Refresh => Glyphs.Refresh,
        BrowserAction.NewFolder => Glyphs.NewFolder,
        BrowserAction.ToggleHiddenFiles => showsHidden ? Glyphs.HideHidden : Glyphs.ShowHidden,
        BrowserAction.EditPermissions => Glyphs.Lock,
        BrowserAction.SelectAll => Glyphs.SelectAll,
        _ => Glyphs.Close,
    };
}
