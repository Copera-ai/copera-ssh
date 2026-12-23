using System.Globalization;
using CoperaSSH.Sftp;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Shell;

/// <summary>Read, write and execute for the owner, the group and others, the special bits, and the same as octal digits.</summary>
internal sealed partial class PermissionEditor : StackPanel
{
    private static readonly PermissionBits[] Columns = [PermissionBits.Read, PermissionBits.Write, PermissionBits.Execute];

    private readonly List<(CheckBox Box, Func<PermissionMode, bool> Read, Func<PermissionMode, bool, PermissionMode> Write)> _boxes = [];
    private readonly TextBox _octal = new() { Header = "Octal", Width = 96, MaxLength = 4 };
    private readonly TextBlock _symbolic = new() { Style = Resource("MonospaceTextStyle"), VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 8) };
    private PermissionMode _mode;
    private bool _isShowing;

    public PermissionEditor(PermissionMode mode)
    {
        _mode = mode;
        Mode = mode;
        Spacing = 16;
        MinWidth = 380;
        Children.Add(MakeGrid());
        Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 12,
            Children =
            {
                MakeBox("Set user ID", value => value.SetUid, (value, on) => value.WithSetUid(on)),
                MakeBox("Set group ID", value => value.SetGid, (value, on) => value.WithSetGid(on)),
                MakeBox("Sticky", value => value.Sticky, (value, on) => value.WithSticky(on)),
            },
        });
        Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16, Children = { _octal, _symbolic } });
        _octal.TextChanged += (_, _) => OnTyped();
        ShowMode(writeOctal: true);
    }

    public event EventHandler? Changed;

    /// <summary><c>null</c> while the digits are not a mode.</summary>
    public PermissionMode? Mode { get; private set; }

    private static Style Resource(string key) => (Style)Application.Current.Resources[key];

    private Grid MakeGrid()
    {
        var grid = new Grid { ColumnSpacing = 16, RowSpacing = 4 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(80) });
        foreach (var _ in Columns)
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(96) });
        }

        foreach (var scope in Enum.GetValues<PermissionScope>())
        {
            var row = grid.RowDefinitions.Count;
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var label = new TextBlock { Text = scope.ToString(), VerticalAlignment = VerticalAlignment.Center };
            Grid.SetRow(label, row);
            grid.Children.Add(label);
            for (var column = 0; column < Columns.Length; column++)
            {
                var bit = Columns[column];
                var box = MakeBox(bit.ToString(), value => value.Has(scope, bit), (value, on) => value.With(scope, bit, on));
                AutomationProperties.SetName(box, string.Create(CultureInfo.InvariantCulture, $"{scope}: {bit}"));
                Grid.SetRow(box, row);
                Grid.SetColumn(box, column + 1);
                grid.Children.Add(box);
            }
        }

        return grid;
    }

    private CheckBox MakeBox(string text, Func<PermissionMode, bool> read, Func<PermissionMode, bool, PermissionMode> write)
    {
        var box = new CheckBox { Content = text, MinWidth = 0 };
        box.Click += (_, _) =>
        {
            _mode = write(_mode, box.IsChecked == true);
            ShowMode(writeOctal: true);
        };
        _boxes.Add((box, read, write));
        return box;
    }

    private void OnTyped()
    {
        if (_isShowing || _octal.Text == _mode.Octal)
        {
            Mode = _mode;
            Changed?.Invoke(this, EventArgs.Empty);
            return;
        }

        if (PermissionMode.ParseOctal(_octal.Text) is { } typed)
        {
            _mode = typed;
            ShowMode(writeOctal: false);
        }
        else
        {
            Mode = null;
            Changed?.Invoke(this, EventArgs.Empty);
        }
    }

    private void ShowMode(bool writeOctal)
    {
        _isShowing = true;
        Mode = _mode;
        foreach (var (box, read, _) in _boxes)
        {
            box.IsChecked = read(_mode);
        }

        if (writeOctal)
        {
            _octal.Text = _mode.Octal;
        }

        _symbolic.Text = _mode.Symbolic;
        _isShowing = false;
        Changed?.Invoke(this, EventArgs.Empty);
    }
}
