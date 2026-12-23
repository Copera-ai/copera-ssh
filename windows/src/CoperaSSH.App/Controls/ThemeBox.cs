using CoperaSSH.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace CoperaSSH.App.Controls;

/// <summary>Picks a terminal theme: a small sample of its colors beside each name.</summary>
public sealed partial class ThemeBox : UserControl
{
    private readonly ChoiceBox _box = new() { HorizontalAlignment = HorizontalAlignment.Stretch };
    private bool _isShowing;

    public ThemeBox()
    {
        foreach (var theme in TerminalTheme.Catalog)
        {
            _box.Items.Add(Row(theme));
        }

        _box.SelectionChanged += (_, _) =>
        {
            if (!_isShowing && _box.SelectedItem is ComboBoxItem { Tag: TerminalTheme theme })
            {
                Chosen?.Invoke(this, theme);
            }
        };
        Content = _box;
    }

    public event EventHandler<TerminalTheme>? Chosen;

    public string Header
    {
        get => (string)_box.Header;
        set => _box.Header = value;
    }

    public TerminalTheme Theme
    {
        get => (TerminalTheme)((ComboBoxItem)_box.SelectedItem).Tag;
        set
        {
            _isShowing = true;
            _box.SelectedItem = _box.Items.OfType<ComboBoxItem>().First(item => ((TerminalTheme)item.Tag).Id == value.Id);
            _isShowing = false;
        }
    }

    public static SolidColorBrush Brush(ThemeColor color) => new(Color.FromArgb(255, color.Red, color.Green, color.Blue));

    private static ComboBoxItem Row(TerminalTheme theme)
    {
        var sample = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        foreach (var index in new[] { 1, 2, 3, 4 })
        {
            sample.Children.Add(new Border { Width = 4, Height = 12, CornerRadius = new CornerRadius(1), Background = Brush(theme.Ansi[index]) });
        }

        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        row.Children.Add(new Border
        {
            Width = 36, Height = 22, CornerRadius = new CornerRadius(4), Padding = new Thickness(7, 0, 0, 0),
            Background = Brush(theme.Background), BorderThickness = new Thickness(1),
            BorderBrush = new SolidColorBrush(Color.FromArgb(60, 128, 128, 128)), Child = sample,
        });
        row.Children.Add(new TextBlock { Text = theme.Name, VerticalAlignment = VerticalAlignment.Center });
        var item = new ComboBoxItem { Content = row, Tag = theme };
        AutomationProperties.SetName(item, theme.Name);
        return item;
    }
}
