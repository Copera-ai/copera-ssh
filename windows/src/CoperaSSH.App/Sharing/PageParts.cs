using CoperaSSH.App.Account;
using CoperaSSH.App.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace CoperaSSH.App.Sharing;

/// <summary>What the pages made of cards with rows have in common.</summary>
internal static class PageParts
{
    public static TextBlock Title(string text)
    {
        var title = GateParts.Text(text, "TitleTextBlockStyle");
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        return title;
    }

    public static StackPanel Card(string title, params IEnumerable<UIElement> children)
    {
        var card = new StackPanel { Style = (Style)Application.Current.Resources["PanelCardStyle"] };
        var heading = GateParts.Text(title, "BodyStrongTextBlockStyle");
        AutomationProperties.SetHeadingLevel(heading, AutomationHeadingLevel.Level2);
        card.Children.Add(heading);
        foreach (var child in children)
        {
            card.Children.Add(child);
        }

        return card;
    }

    public static StackPanel Buttons(params IEnumerable<UIElement> buttons)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var button in buttons)
        {
            row.Children.Add(button);
        }

        return row;
    }

    /// <param name="text">What it shows.</param>
    /// <param name="name">Unique on the page, and what a screen reader says: the focus is found again by it.</param>
    /// <param name="action">What it does.</param>
    /// <param name="isPrimary">The main action of the card.</param>
    public static Button Action(string text, string name, Action action, bool isPrimary = false)
    {
        var button = GateParts.Button(text, null, action, isPrimary);
        button.HorizontalAlignment = HorizontalAlignment.Left;
        AutomationProperties.SetName(button, name);
        return button;
    }

    /// <summary>An icon, two lines, and what can be done at the end.</summary>
    public static Grid Row(string glyph, string title, string detail, params IEnumerable<UIElement> end)
    {
        var text = new StackPanel
        {
            VerticalAlignment = VerticalAlignment.Center,
            Children = { OneLine(title, "BodyTextBlockStyle"), OneLine(detail, "SecondaryTextStyle") },
        };
        var actions = Buttons(end);
        actions.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(text, 1);
        Grid.SetColumn(actions, 2);
        return new Grid
        {
            ColumnSpacing = 12, MinHeight = 44,
            ColumnDefinitions =
            {
                new ColumnDefinition { Width = GridLength.Auto }, new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto },
            },
            Children = { new FontIcon { Glyph = glyph, FontSize = 20 }, text, actions },
        };
    }

    /// <summary>
    /// Draws again and gives the keyboard back to the control with the same name, or to the first one of the page when it
    /// is gone: left alone, it would jump to the tabs in the title bar.
    /// </summary>
    public static void Redraw(FrameworkElement page, Action draw)
    {
        var name = VisualTree.HasFocus(page) && FocusManager.GetFocusedElement(page.XamlRoot) is Control focused ? AutomationProperties.GetName(focused) : "";
        draw();
        if (name.Length > 0)
        {
            page.UpdateLayout();
            var next = VisualTree.Find<Control>(page, control => AutomationProperties.GetName(control) == name)
                ?? FocusManager.FindFirstFocusableElement(page) as Control;
            next?.Focus(FocusState.Programmatic);
        }
    }

    private static TextBlock OneLine(string text, string style)
    {
        var line = GateParts.Text(text, style);
        (line.TextWrapping, line.TextTrimming) = (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis);
        return line;
    }
}
