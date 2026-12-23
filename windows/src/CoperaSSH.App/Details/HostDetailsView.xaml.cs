using System.ComponentModel;
using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Details;

/// <summary>Host details. Every edit saves itself.</summary>
public sealed partial class HostDetailsView : UserControl
{
    internal HostDetailsView(HostDetailsModel model)
    {
        Model = model;
        InitializeComponent();
        ParentBox.Attach(model);
        Ssh.Attach(model);
        ThemeBox.Chosen += (_, theme) => Model.Theme = theme;
        model.PropertyChanged += OnModelChanged;
        Loaded += (_, _) =>
        {
            if (model.IsDraft)
            {
                AddressBox.Focus(FocusState.Programmatic);
            }
        };
        Unloaded += (_, _) =>
        {
            model.PropertyChanged -= OnModelChanged;
            Bindings.StopTracking();
        };
        ShowRest();
    }

    public HostDetailsModel Model { get; }

    private void OnModelChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (change.PropertyName is null or "" or nameof(HostDetailsModel.Tags) or nameof(HostDetailsModel.Theme))
        {
            ShowRest();
        }
    }

    private void ShowRest()
    {
        ThemeBox.IsEnabled = Model.IsSaved;
        ThemeBox.Theme = Model.Theme;
        if (TagChips.Children.OfType<Button>().Select(chip => (string)chip.Tag).SequenceEqual(Model.Tags))
        {
            return;
        }

        TagChips.Children.Clear();
        foreach (var tag in Model.Tags)
        {
            TagChips.Children.Add(Chip(tag));
        }
    }

    private Button Chip(string tag)
    {
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        content.Children.Add(new TextBlock { Text = tag, MaxWidth = 220, TextTrimming = TextTrimming.CharacterEllipsis });
        content.Children.Add(new FontIcon { Glyph = Glyphs.Close, FontSize = 9 });
        var chip = new Button { Content = content, Tag = tag, CornerRadius = new CornerRadius(14), Padding = new Thickness(10, 3, 10, 4) };
        AutomationProperties.SetName(chip, $"Remove tag {tag}");
        ToolTipService.SetToolTip(chip, "Remove tag");
        chip.Click += (_, _) => Model.RemoveTag(tag);
        return chip;
    }

    private void OnTagFocus(object sender, RoutedEventArgs e) => TagBox.ItemsSource = Model.FindTags(TagBox.Text);

    private void OnTagTyped(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args)
    {
        if (args.Reason == AutoSuggestionBoxTextChangeReason.UserInput)
        {
            TagBox.ItemsSource = Model.FindTags(TagBox.Text);
        }
    }

    private void OnTagSubmitted(AutoSuggestBox sender, AutoSuggestBoxQuerySubmittedEventArgs args)
    {
        Model.AddTag(args.ChosenSuggestion as string ?? args.QueryText);
        TagBox.Text = "";
    }
}
