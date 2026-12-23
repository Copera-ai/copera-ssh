using CoperaSSH.Desktop;
using CoperaSSH.Sftp;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Shell;

/// <summary>Both files of a name that is taken, and what to do. Starts at the answer that loses nothing.</summary>
internal sealed partial class ConflictChoice : StackPanel
{
    private static readonly (string Text, ConflictResolution Resolution)[] Choices =
    [
        ("Keep both", ConflictResolution.KeepBoth),
        ("Overwrite", ConflictResolution.Overwrite),
        ("Skip", ConflictResolution.Skip),
    ];

    private readonly RadioButtons _choice = new() { Header = "What to do", MaxColumns = 3 };
    private readonly CheckBox _all = new() { Content = "Do the same for the rest of these transfers" };

    public ConflictChoice(ConflictQuestion question)
    {
        Spacing = 16;
        MinWidth = 420;
        Children.Add(new TextBlock { Text = question.Message, TextWrapping = TextWrapping.Wrap });
        if (question.Warning is { } warning)
        {
            Children.Add(new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Warning, Message = warning });
        }

        Children.Add(new StackPanel
        {
            Style = (Style)Application.Current.Resources["PanelCardStyle"],
            Children = { Side(question.SourceLabel, question.SourceDetail), Side("Already there", question.ExistingDetail) },
        });
        foreach (var (text, _) in Choices)
        {
            _choice.Items.Add(text);
        }

        _choice.SelectedIndex = Array.FindIndex(Choices, choice => choice.Resolution == question.Suggested);
        Children.Add(_choice);
        if (question.CanApplyToAll)
        {
            Children.Add(_all);
        }
    }

    public ConflictDecision Decision => new(_choice.SelectedIndex < 0 ? ConflictResolution.Skip : Choices[_choice.SelectedIndex].Resolution, _all.IsChecked == true);

    private static Grid Side(string label, string detail)
    {
        var text = new TextBlock { Text = detail, Style = (Style)Application.Current.Resources["SecondaryTextStyle"], HorizontalAlignment = HorizontalAlignment.Right };
        return new Grid { Children = { new TextBlock { Text = label }, text } };
    }
}
