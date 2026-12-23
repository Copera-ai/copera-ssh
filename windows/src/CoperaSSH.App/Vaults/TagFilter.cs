using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Vaults;

/// <summary>The tag filter: search, one radio button per tag with rename and delete, and Clear selection.</summary>
internal static class TagFilter
{
    private const double Width = 260;

    public static Flyout Create(MainModel model)
    {
        var flyout = new Flyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedRight };
        flyout.Opening += (_, _) => flyout.Content = model.Snapshot.Tags.Count == 0 ? Explanation() : Choices(model, flyout);
        return flyout;
    }

    private static StackPanel Explanation()
    {
        var panel = new StackPanel { Width = Width, Spacing = 4 };
        panel.Children.Add(new TextBlock { Text = "Add tags", Style = Resource("BodyStrongTextBlockStyle") });
        panel.Children.Add(new TextBlock
        {
            Text = "Tags help you filter hosts. Add one when editing a host.",
            TextWrapping = TextWrapping.Wrap,
            Style = Resource("SecondaryTextStyle"),
        });
        return panel;
    }

    private static StackPanel Choices(MainModel model, Flyout flyout)
    {
        var search = new TextBox { PlaceholderText = "Search tags" };
        AutomationProperties.SetName(search, "Search tags");
        var rows = new StackPanel();
        var clear = new Button { Content = "Clear selection", HorizontalAlignment = HorizontalAlignment.Stretch, IsEnabled = model.TagFilter is not null };
        clear.Click += (_, _) =>
        {
            model.TagFilter = null;
            flyout.Hide();
        };
        search.TextChanged += (_, _) => Fill();
        Fill();
        var panel = new StackPanel { Width = Width, Spacing = 8 };
        panel.Children.Add(search);
        panel.Children.Add(new ScrollViewer { Content = rows, MaxHeight = 320 });
        panel.Children.Add(clear);
        return panel;

        void Fill()
        {
            rows.Children.Clear();
            foreach (var tag in model.Snapshot.Tags.Where(tag => tag.Contains(search.Text, StringComparison.CurrentCultureIgnoreCase)))
            {
                rows.Children.Add(Row(tag));
            }
        }

        Grid Row(string tag)
        {
            var row = new Grid { ColumnDefinitions = { new() { Width = new(1, GridUnitType.Star) }, new() { Width = GridLength.Auto }, new() { Width = GridLength.Auto } } };
            var choice = new RadioButton
            {
                Content = new TextBlock { Text = tag, TextTrimming = TextTrimming.CharacterEllipsis },
                GroupName = "Tags",
                IsChecked = model.TagFilter == tag,
            };
            AutomationProperties.SetName(choice, tag);
            choice.Click += (_, _) =>
            {
                model.TagFilter = tag;
                clear.IsEnabled = true;
            };
            row.Children.Add(choice);
            row.Children.Add(Action(1, $"Rename tag {tag}", Glyphs.Edit, () => model.RenameTagAsync(tag)));
            row.Children.Add(Action(2, $"Delete tag {tag}", Glyphs.Delete, () => model.DeleteTagAsync(tag)));
            return row;
        }

        Button Action(int column, string name, string glyph, Func<Task> work)
        {
            var button = new Button { Content = new FontIcon { Glyph = glyph, FontSize = 14 }, Style = Resource("IconButtonStyle") };
            AutomationProperties.SetName(button, name);
            ToolTipService.SetToolTip(button, name);
            Grid.SetColumn(button, column);
            button.Click += (_, _) =>
            {
                flyout.Hide(); // A dialog follows.
                Guarded.Run(work);
            };
            return button;
        }
    }

    private static Style Resource(string key) => (Style)Application.Current.Resources[key];
}
