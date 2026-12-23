using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using CoperaSSH.Sftp;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;
using Windows.UI.Core;

namespace CoperaSSH.App.Sftp;

// Keys, menus and dragging.
public sealed partial class BrowserView
{
    private const string DragFormat = "SftpPanePaths";

    /// <summary>What is being dragged within the window.</summary>
    private static (SftpPane Pane, IReadOnlyList<string> Paths)? _dragged;

    private FileRow? _dropRow;

    private static bool IsDown(VirtualKey key) => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    private void Run(BrowserAction action) => Guarded.Run(() => _sftp.RunAsync(_pane, action));

    /// <summary>From anywhere in the pane.</summary>
    private void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        var (control, shift, alt) = (IsDown(VirtualKey.Control), IsDown(VirtualKey.Shift), IsDown(VirtualKey.Menu));
        Action? run = (e.Key, control, shift, alt) switch
        {
            (VirtualKey.F, true, false, false) => () => FilterBox.Focus(FocusState.Programmatic),
            (VirtualKey.L, true, false, false) or (VirtualKey.D, false, false, true) or (VirtualKey.F4, false, false, false) => _browser.BeginEditingPath,
            (VirtualKey.F5, false, false, false) or (VirtualKey.R, true, false, false) => () => Run(BrowserAction.Refresh),
            (VirtualKey.N, true, true, false) => () => Run(BrowserAction.NewFolder),
            (VirtualKey.H, true, false, false) => () => Run(BrowserAction.ToggleHiddenFiles),
            (VirtualKey.Left, false, false, true) => () => Leave(_browser.GoBackAsync),
            (VirtualKey.Right, false, false, true) => () => Leave(_browser.GoForwardAsync),
            (VirtualKey.Up, false, false, true) => () => Leave(_browser.GoUpAsync),
            _ => null,
        };
        if (run is not null)
        {
            e.Handled = true;
            run();
        }
    }

    /// <summary>On the list, before the list itself.</summary>
    private void OnListKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.OriginalSource is TextBox || IsDown(VirtualKey.Control) || IsDown(VirtualKey.Shift) || IsDown(VirtualKey.Menu))
        {
            return;
        }

        Action? run = e.Key switch
        {
            VirtualKey.Enter => OpenSelection,
            VirtualKey.Back => () => Leave(_browser.GoUpAsync),
            VirtualKey.Delete => () => Run(BrowserAction.Delete),
            VirtualKey.F2 => () => Run(BrowserAction.Rename),
            _ => null,
        };
        if (run is null)
        {
            return;
        }

        e.Handled = true;

        // A key that is held acts once: Enter would go down folder by folder and then open a file. While a folder loads,
        // the selection is still that of the one before.
        if (!e.KeyStatus.WasKeyDown && !(e.Key == VirtualKey.Enter && _browser.IsLoading))
        {
            run();
        }
    }

    private FileRow? RowAt(object source) => VisualTree.FindAbove<ListViewItem>(source, Files)?.Content as FileRow;

    private void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (RowAt(e.OriginalSource) is { IsRenaming: false } row)
        {
            Guarded.Run(() => _sftp.OpenAsync(_pane, row.Entry));
        }
    }

    private void OnListTapped(object sender, TappedRoutedEventArgs e)
    {
        if (RowAt(e.OriginalSource) is null && VisualTree.FindAbove<ScrollBar>(e.OriginalSource, Files) is null)
        {
            Files.SelectedItems.Clear();
            TakeFocus();
        }
    }

    /// <summary>A row outside the selection becomes the selection.</summary>
    private void OnMenuRequested(UIElement sender, ContextRequestedEventArgs e)
    {
        if (e.OriginalSource is TextBox)
        {
            return;
        }

        var row = RowAt(e.OriginalSource);
        if (row is not null && !_browser.Selection.Contains(row.Entry.Path))
        {
            Files.SelectedItem = row;
        }

        var menu = new MenuFlyout();
        FileMenus.Fill(menu, _sftp, _pane, row is null ? FileMenus.OfFolder : FileMenus.OfRow);
        e.Handled = true;
        if (e.TryGetPosition(Files, out var position))
        {
            menu.ShowAt(Files, position);
        }
        else
        {
            menu.ShowAt(e.OriginalSource as FrameworkElement ?? Files);
        }
    }

    // Dragging

    private void OnDragStarting(object sender, DragItemsStartingEventArgs e)
    {
        List<string> paths = [.. e.Items.OfType<FileRow>().Select(row => row.Entry.Path)];
        if (_pane.Renaming is not null || paths.Count == 0)
        {
            e.Cancel = true;
            return;
        }

        _dragged = (_pane, paths);
        e.Data.SetData(DragFormat, ""); // Other apps cannot use the paths.
        e.Data.RequestedOperation = DataPackageOperation.Copy;
    }

    private void OnDragEnded(ListViewBase sender, DragItemsCompletedEventArgs args) => _dragged = _dragged?.Pane == _pane ? null : _dragged;

    private void OnDragOver(object sender, DragEventArgs e)
    {
        var isOurs = e.DataView.Contains(DragFormat) && _dragged is not null;
        var row = RowUnder(e) is { Entry.IsNavigable: true } over && !(isOurs && _dragged!.Value.Paths.Contains(over.Entry.Path)) ? over : null;
        var accepts = (isOurs || e.DataView.Contains(StandardDataFormats.StorageItems))
            && SftpModel.CanDrop(isOurs ? _dragged!.Value.Pane : null, _pane, row?.Entry.Path);
        e.AcceptedOperation = accepts ? DataPackageOperation.Copy : DataPackageOperation.None;
        e.Handled = true;
        ShowDropRow(accepts ? row : null);
        if (accepts)
        {
            e.DragUIOverride.Caption = $"Copy to {row?.Entry.Name ?? _pane.Title}";
        }
    }

    /// <summary>The source of a drag event is the list itself, whatever is under the pointer.</summary>
    private FileRow? RowUnder(DragEventArgs e) => VisualTreeHelper.FindElementsInHostCoordinates(e.GetPosition(null), Files)
        .OfType<ListViewItem>().FirstOrDefault()?.Content as FileRow;

    private void OnDragLeave(object sender, DragEventArgs e) => ShowDropRow(null);

    private void OnDrop(object sender, DragEventArgs e)
    {
        var folder = _dropRow?.Entry.Path;
        ShowDropRow(null);
        e.Handled = true;
        if (e.DataView.Contains(DragFormat) && _dragged is { } dragged)
        {
            _sftp.Copy(dragged.Pane, dragged.Paths, _pane, folder);
            return;
        }

        var deferral = e.GetDeferral();
        Guarded.Run(async () =>
        {
            try
            {
                var items = await e.DataView.GetStorageItemsAsync();
                _sftp.Copy(null, [.. items.Select(item => item.Path).Where(path => path.Length > 0)], _pane, folder);
            }
            finally
            {
                deferral.Complete();
            }
        });
    }

    private void ShowDropRow(FileRow? row)
    {
        if (_dropRow != row)
        {
            _dropRow?.IsDropTarget = false;
            _dropRow = row;
            row?.IsDropTarget = true;
        }
    }
}
