using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Account;

/// <summary>A recovery key as numbered groups, four in a row.</summary>
internal sealed partial class RecoveryKeyGrid : Grid
{
    private const int GroupsInRow = 4;

    public RecoveryKeyGrid(string recoveryKey)
    {
        (ColumnSpacing, RowSpacing) = (8, 8);
        AutomationProperties.SetName(this, "Recovery key");
        for (var column = 0; column < GroupsInRow; column++)
        {
            ColumnDefinitions.Add(new ColumnDefinition());
        }

        var groups = recoveryKey.Split('-');
        for (var index = 0; index < groups.Length; index++)
        {
            if (index % GroupsInRow == 0)
            {
                RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            }

            var cell = new Border
            {
                Style = (Style)Application.Current.Resources["KeyGroupStyle"],
                Child = new StackPanel
                {
                    Children =
                    {
                        Text($"{index + 1}", "SecondaryTextStyle", 11),
                        Text(groups[index], "MonospaceTextStyle", 16),
                    },
                },
            };
            SetColumn(cell, index % GroupsInRow);
            SetRow(cell, index / GroupsInRow);
            Children.Add(cell);
        }
    }

    /// <summary>"Copy" and "Save as file…".</summary>
    public static Grid Actions(AccountModel account, string recoveryKey)
    {
        var copy = GateParts.Button("Copy", Glyphs.Copy, () => account.CopyRecoveryKey(recoveryKey));
        var save = GateParts.Button("Save as file…", Glyphs.Save, () => Guarded.Run(() => account.SaveRecoveryKeyAsync(recoveryKey)));
        SetColumn(save, 1);
        return new Grid { ColumnSpacing = 8, ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition() }, Children = { copy, save } };
    }

    private static TextBlock Text(string text, string style, double size) => new()
    {
        Text = text, Style = (Style)Application.Current.Resources[style], FontSize = size, HorizontalAlignment = HorizontalAlignment.Center,
    };
}
