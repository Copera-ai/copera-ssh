using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Controls;

/// <summary>
/// A menu that is filled when it opens. Each opening gets a menu of its own: when the items of one that was open before are
/// replaced, WinUI shows the new ones, but clicking them does nothing.
/// </summary>
internal static class FreshMenu
{
    /// <param name="attach">Gives the menu to its control, as its flyout or context flyout.</param>
    /// <param name="fill">Adds the items.</param>
    public static void Attach(Action<MenuFlyout> attach, Action<MenuFlyout> fill)
    {
        var menu = new MenuFlyout();
        menu.Opening += (_, _) =>
        {
            if (menu.Items.Count == 0)
            {
                fill(menu);
            }
        };
        menu.Closed += (_, _) => Attach(attach, fill);
        attach(menu);
    }
}
