using System.ComponentModel;
using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace CoperaSSH.App.Sftp;

/// <summary>One line of a file list: icon, name with the permissions below it, date, size and kind.</summary>
public sealed partial class FileRowView : UserControl
{
    private FileRow? _row;

    public FileRowView()
    {
        InitializeComponent();
        DataContextChanged += (_, e) => Attach(e.NewValue as FileRow);
    }

    private void Attach(FileRow? row)
    {
        if (_row == row)
        {
            return;
        }

        if (_row is not null)
        {
            _row.PropertyChanged -= OnRowChanged;
        }

        _row = row;
        if (row is not null)
        {
            row.PropertyChanged += OnRowChanged;
            Refresh(row);
        }
    }

    private void OnRowChanged(object? sender, PropertyChangedEventArgs change) => Refresh(_row!);

    private void Refresh(FileRow row)
    {
        var entry = row.Entry;
        Icon.Glyph = FileRow.GlyphOf(entry);
        Icon.Style = (Style)Application.Current.Resources[entry.IsNavigable ? "FolderIconStyle" : "FileIconStyle"];
        ShowName(entry.Name, row.Filter);
        PermissionsText.Text = FileText.Permissions(entry);
        PermissionsText.Visibility = Show.IfText(PermissionsText.Text);
        (DateText.Text, SizeText.Text, KindText.Text) = (FileText.Date(entry.Modified), FileText.Size(entry), FileText.Kind(entry));
        DateColumn.Width = new GridLength(row.Columns.Date);
        SizeColumn.Width = new GridLength(row.Columns.Size);
        KindColumn.Width = new GridLength(row.Columns.Kind);
        DropFrame.Visibility = Show.If(row.IsDropTarget);
        Root.Opacity = entry.IsHidden ? 0.6 : 1;
        ShowEditor(row);
    }

    private void ShowName(string name, string filter)
    {
        NameText.Text = name;
        NameText.TextHighlighters.Clear();
        var start = filter.NonBlank() is { } text ? name.IndexOf(text, StringComparison.CurrentCultureIgnoreCase) : -1;
        if (start >= 0)
        {
            var mark = new TextHighlighter
            {
                Background = ThemeBrush.For(this, "AccentFillColorDefaultBrush"), Foreground = ThemeBrush.For(this, "TextOnAccentFillColorPrimaryBrush"),
            };
            mark.Ranges.Add(new TextRange { StartIndex = start, Length = Math.Min(filter.Trim().Length, name.Length - start) });
            NameText.TextHighlighters.Add(mark);
        }
    }

    private void ShowEditor(FileRow row)
    {
        var isShown = NameBox.Visibility == Visibility.Visible;
        if (isShown == row.IsRenaming)
        {
            return;
        }

        NameBox.Visibility = Show.If(row.IsRenaming);
        NameText.Visibility = Show.IfNot(row.IsRenaming);
        if (row.IsRenaming)
        {
            NameBox.Text = row.Entry.Name;
            DispatcherQueue.TryEnqueue(() =>
            {
                // Without the extension, as Explorer does: that part seldom changes.
                var extension = row.Entry.IsNavigable ? 0 : FileText.Extension(NameBox.Text).Length;
                NameBox.Focus(FocusState.Programmatic);
                NameBox.Select(0, NameBox.Text.Length - (extension > 0 ? extension + 1 : 0));
            });
        }
    }

    private void OnNameKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key is VirtualKey.Enter or VirtualKey.Escape && _row is { } row)
        {
            e.Handled = true;
            row.EndRename(e.Key == VirtualKey.Enter ? NameBox.Text : null);
        }
    }

    private void OnNameLostFocus(object sender, RoutedEventArgs e)
    {
        if (_row is { IsRenaming: true } row && NameBox.ContextFlyout?.IsOpen != true)
        {
            row.EndRename(NameBox.Text);
        }
    }
}
