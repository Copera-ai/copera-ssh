using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Account;

/// <summary>What the account screens and dialogs are made of.</summary>
internal static class GateParts
{
    public static Button Button(string text, string? glyph, Action action, bool isPrimary = false)
    {
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (glyph is not null)
        {
            content.Children.Add(new FontIcon { Glyph = glyph, FontSize = 14 });
        }

        content.Children.Add(new TextBlock { Text = text });
        var button = new Button { Content = content, HorizontalAlignment = HorizontalAlignment.Stretch };
        if (isPrimary)
        {
            button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        }

        AutomationProperties.SetName(button, text);
        button.Click += (_, _) => action();
        return button;
    }

    /// <summary>The action of an <see cref="InfoBar"/>, as wide as its text.</summary>
    public static Button BarButton(string text, Action action)
    {
        var button = Button(text, null, action);
        button.HorizontalAlignment = HorizontalAlignment.Left;
        return button;
    }

    public static HyperlinkButton Link(string text, Action action)
    {
        var link = new HyperlinkButton { Content = text, HorizontalAlignment = HorizontalAlignment.Center };
        link.Click += (_, _) => action();
        return link;
    }

    public static TextBlock Text(string text, string style = "GateTextStyle") =>
        new() { Text = text, TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources[style] };

    /// <summary>The six digits both devices show.</summary>
    public static TextBlock Code(string code)
    {
        var text = new TextBlock
        {
            Text = code, FontSize = 40, FontFamily = new Microsoft.UI.Xaml.Media.FontFamily("Cascadia Mono, Consolas"), CharacterSpacing = 80,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center, IsTextSelectionEnabled = true,
        };
        AutomationProperties.SetName(text, $"Code {string.Join(' ', code.Where(char.IsAsciiDigit))}");
        AutomationProperties.SetLiveSetting(text, AutomationLiveSetting.Assertive);
        return text;
    }

    public static StackPanel Waiting(string text)
    {
        var line = Text(text);
        AutomationProperties.SetLiveSetting(line, AutomationLiveSetting.Polite);
        return new StackPanel { Spacing = 12, Children = { new ProgressBar { IsIndeterminate = true }, line } };
    }
}
