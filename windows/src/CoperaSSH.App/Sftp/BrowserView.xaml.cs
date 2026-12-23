using System.Collections.ObjectModel;
using System.ComponentModel;
using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.Sftp;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace CoperaSSH.App.Sftp;

/// <summary>The files of one pane: where it is, the list, and what went wrong.</summary>
public sealed partial class BrowserView : UserControl
{
    /// <summary>More changes than this build the list again, which is faster than changing it.</summary>
    private const int MaxChanges = 200;

    private readonly SftpModel _sftp;
    private readonly SftpPane _pane;
    private readonly BrowserModel _browser;
    private ObservableCollection<FileRow> _rows = [];
    private FileColumns _columns = FileColumns.For(double.MaxValue);
    private (string Path, BrowserSort Sort) _shown;
    private bool _isShowingSelection;

    internal BrowserView(SftpModel sftp, SftpPane pane, BrowserModel browser)
    {
        (_sftp, _pane, _browser) = (sftp, pane, browser);
        InitializeComponent();
        SourceText.Text = pane.Title;
        SourceIcon.Glyph = browser.FileSystem.IsRemote ? Glyphs.Host : Glyphs.ThisPc;
        AutomationProperties.SetName(SourceButton, $"{pane.Title}, choose another host");
        AutomationProperties.SetName(Files, $"Files of {pane.Title}");
        FreshMenu.Attach(menu => ActionsButton.Flyout = menu, menu => FileMenus.Fill(menu, _sftp, _pane, FileMenus.Everything));
        FreshMenu.Attach(menu => PlacesButton.Flyout = menu, FillPlaces);
        Files.ContainerContentChanging += (_, e) =>
        {
            if (e.Item is FileRow row)
            {
                AutomationProperties.SetName(e.ItemContainer, row.ToString());
            }
        };
        browser.PropertyChanged += OnBrowserChanged;
        ShowPlace();
        ShowEntries();
        ShowState();
    }

    internal void Close() => _browser.PropertyChanged -= OnBrowserChanged;

    internal void TakeFocus() => FocusSelection();

    /// <summary>The pane's own state: the bar at the bottom and the name being edited.</summary>
    internal void ShowState()
    {
        Notice.Message = _pane.Message ?? "";
        Notice.IsOpen = _pane.Message is not null;
        Notice.IsClosable = !_pane.IsConnectionLost;
        ReconnectButton.Visibility = Show.If(_pane.IsConnectionLost);
        var wasRenaming = _rows.Any(row => row.IsRenaming);
        UpdateRows();
        if (wasRenaming && _pane.Renaming is null)
        {
            DispatcherQueue.TryEnqueue(FocusSelection);
        }
    }

    private void OnBrowserChanged(object? sender, PropertyChangedEventArgs change)
    {
        switch (change.PropertyName)
        {
            case nameof(BrowserModel.VisibleEntries):
                ShowEntries();
                break;
            case nameof(BrowserModel.Selection):
                ShowSelection();
                break;
            case nameof(BrowserModel.IsLoading):
                Busy.IsActive = _browser.IsLoading;
                break;
            case nameof(BrowserModel.IsEditingPath):
                ShowPathEditor();
                break;
        }

        ShowPlace();
    }

    // The path

    private void ShowPlace()
    {
        BackButton.IsEnabled = _browser.CanGoBack;
        ForwardButton.IsEnabled = _browser.CanGoForward;
        UpButton.IsEnabled = _browser.CanGoUp;
        var crumbs = _browser.Breadcrumbs.Select(crumb => new PathPart(crumb)).ToList();
        if (Path.ItemsSource is not IReadOnlyList<PathPart> shown || !shown.SequenceEqual(crumbs))
        {
            Path.ItemsSource = crumbs;
        }
    }

    private void ShowPathEditor()
    {
        if (!_browser.IsEditingPath && VisualTree.HasFocus(PathBox))
        {
            TakeFocus(); // Before the field goes, or the keyboard ends up on the next button.
        }

        PathBox.Visibility = Show.If(_browser.IsEditingPath);
        PathArea.Visibility = Show.IfNot(_browser.IsEditingPath);
        if (_browser.IsEditingPath)
        {
            PathBox.Text = _browser.EditablePath;
            PathBox.Focus(FocusState.Programmatic);
            PathBox.SelectAll();
        }
    }

    private void FillPlaces(MenuFlyout menu)
    {
        menu.Items.Add(FileMenus.Item("Home", "\uE80F", () => Go("~")));
        foreach (var root in _browser.FileSystem.Roots)
        {
            menu.Items.Add(FileMenus.Item(root, "\uEDA2", () => Go(root)));
        }

        void Go(string path) => Guarded.Run(() => _browser.NavigateAsync(path));
    }

    private void OnPathTapped(object sender, TappedRoutedEventArgs e)
    {
        if (VisualTree.FindAbove<BreadcrumbBarItem>(e.OriginalSource, PathArea) is null)
        {
            _browser.BeginEditingPath();
        }
    }

    private void OnCrumbClicked(BreadcrumbBar sender, BreadcrumbBarItemClickedEventArgs args) =>
        Leave(() => _browser.NavigateAsync(((PathPart)args.Item).Path));

    private void OnPathKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            e.Handled = true;
            _browser.EditablePath = PathBox.Text;
            Guarded.Run(_browser.CommitEditedPathAsync);
        }
        else if (e.Key == VirtualKey.Escape)
        {
            e.Handled = true;
            _browser.CancelEditingPath();
        }
    }

    private void OnPathLostFocus(object sender, RoutedEventArgs e)
    {
        if (_browser is { IsEditingPath: true, IsLoading: false } && PathBox.ContextFlyout?.IsOpen != true)
        {
            _browser.CancelEditingPath();
        }
    }

    private void OnBack(object sender, RoutedEventArgs e) => Leave(_browser.GoBackAsync);

    private void OnForward(object sender, RoutedEventArgs e) => Leave(_browser.GoForwardAsync);

    private void OnUp(object sender, RoutedEventArgs e) => Leave(_browser.GoUpAsync);

    /// <summary>Goes to another folder. The one just left is selected there, if it is in sight.</summary>
    private void Leave(Func<Task> go) => Guarded.Run(async () =>
    {
        var left = _browser.Path;
        await go();
        while (left != _browser.Path && _browser.FileSystem.GetParent(left) is var parent && parent != left && !IsSame(parent, _browser.Path))
        {
            left = parent; // Several steps up: the folder on the way.
        }

        if (left != _browser.Path && _browser.VisibleEntries.FirstOrDefault(entry => IsSame(entry.Path, left)) is { } entry)
        {
            SelectForKeyboard(entry.Path);
        }

        // The drive of a Windows server is "/C:" as a parent, and "/C:/" once it is open.
        static bool IsSame(string path, string other) => path.TrimEnd('/') == other.TrimEnd('/');
    });

    /// <summary>Enter: in a folder it opens, the next key starts at the first row.</summary>
    private void OpenSelection() => Guarded.Run(async () =>
    {
        var left = _browser.Path;
        await _sftp.RunAsync(_pane, BrowserAction.Open);
        if (left != _browser.Path && _browser.Selection.Count == 0 && _browser.VisibleEntries is [var first, ..])
        {
            SelectForKeyboard(first.Path);
        }
    });

    private void SelectForKeyboard(string path)
    {
        _browser.Selection = new HashSet<string> { path };
        DispatcherQueue.TryEnqueue(() =>
        {
            if (VisualTree.HasFocus(Files))
            {
                FocusSelection();
            }
        });
    }

    // The list

    private void ShowEntries()
    {
        var hadFocus = VisualTree.HasFocus(Files) || (IsLoaded && Equals(FocusManager.GetFocusedElement(XamlRoot), this));
        var old = _rows.ToDictionary(row => row.Entry.Path);
        List<FileRow> wanted = [.. _browser.VisibleEntries.Select(entry => old.GetValueOrDefault(entry.Path) ?? NewRow(entry))];
        var place = (_browser.Path, _browser.Sort);
        var kept = wanted.Count(row => old.ContainsKey(row.Entry.Path));
        _isShowingSelection = true;
        if (_shown != place || wanted.Count + old.Count - (2 * kept) > MaxChanges || Files.ItemsSource is null)
        {
            _rows = [.. wanted];
            Files.ItemsSource = _rows;
        }
        else
        {
            CollectionSync.Update(_rows, wanted, row => row.Entry.Path);
        }

        _isShowingSelection = false;
        _shown = place;
        UpdateRows();
        ShowSelection();
        ShowHeaders();
        EmptyText.Text = _rows.Count > 0 || _browser.Path.Length == 0 ? ""
            : _browser.FilterText.NonBlank() is not null ? "No matches" : "This folder is empty";
        if (hadFocus)
        {
            DispatcherQueue.TryEnqueue(FocusSelection); // The row that had the keyboard may be gone.
        }
    }

    private FileRow NewRow(FileEntry entry) => new(entry, _columns, name =>
    {
        if (name is null)
        {
            _pane.CancelRename();
        }
        else
        {
            Guarded.Run(() => _pane.CommitRenameAsync(name));
        }
    });

    private void UpdateRows()
    {
        var entries = _browser.VisibleEntries;
        for (var index = 0; index < Math.Min(_rows.Count, entries.Count); index++)
        {
            _rows[index].Update(entries[index], _columns, _browser.FilterText, _pane.Renaming == entries[index].Path);
        }
    }

    private void FocusSelection()
    {
        if (_pane.Renaming is not null)
        {
            return;
        }

        Files.UpdateLayout(); // A list just filled has no rows yet, and the keyboard would go to the first button of the pane.
        if (Files.SelectedItem is { } item && Files.ContainerFromItem(item) is ListViewItem container)
        {
            container.Focus(FocusState.Programmatic);
        }
        else
        {
            // An empty list does not take the keyboard; the shortcuts of the pane must work all the same.
            IsTabStop = _rows.Count == 0;
            _ = Files.Focus(FocusState.Programmatic) || Focus(FocusState.Programmatic);
        }
    }

    private void ShowSelection()
    {
        var wanted = _browser.Selection;
        if (wanted.SetEquals(SelectedPaths()))
        {
            return;
        }

        _isShowingSelection = true;
        if (wanted.Count == _rows.Count)
        {
            Files.SelectAll();
        }
        else
        {
            Files.SelectedItems.Clear();
            foreach (var row in _rows.Where(row => wanted.Contains(row.Entry.Path)))
            {
                Files.SelectedItems.Add(row);
            }
        }

        _isShowingSelection = false;
        if (Files.SelectedItems.Count == 1)
        {
            Files.ScrollIntoView(Files.SelectedItem);
        }
    }

    private HashSet<string> SelectedPaths() => [.. Files.SelectedItems.OfType<FileRow>().Select(row => row.Entry.Path)];

    private void OnSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_isShowingSelection)
        {
            _browser.Selection = SelectedPaths();
        }
    }

    private void OnListSizeChanged(object sender, SizeChangedEventArgs e)
    {
        var columns = FileColumns.For(e.NewSize.Width);
        if (_columns != columns)
        {
            _columns = columns;
            UpdateRows();
        }

        ShowHeaders();
    }

    private void ShowHeaders()
    {
        DateColumn.Width = new GridLength(_columns.Date);
        SizeColumn.Width = new GridLength(_columns.Size);
        KindColumn.Width = new GridLength(_columns.Kind);
        ShowHeader(NameHeader, BrowserSortKey.Name);
        ShowHeader(DateHeader, BrowserSortKey.Date);
        ShowHeader(SizeHeader, BrowserSortKey.Size);
        ShowHeader(KindHeader, BrowserSortKey.Kind);
    }

    private void ShowHeader(Button header, BrowserSortKey key)
    {
        var (title, sort) = (FileText.TitleOf(key), _browser.Sort);
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        content.Children.Add(new TextBlock { Text = title, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] });
        if (sort.Key == key)
        {
            content.Children.Add(new FontIcon { Glyph = sort.Ascending ? Glyphs.ChevronUp : Glyphs.ChevronDown, FontSize = 8 });
        }

        header.Content = content;
        header.Visibility = Show.If(key switch { BrowserSortKey.Date => _columns.Date > 0, BrowserSortKey.Kind => _columns.Kind > 0, _ => true });
        AutomationProperties.SetName(header, sort.Key != key ? $"Sort by {title}" : $"{title}, sorted {(sort.Ascending ? "ascending" : "descending")}");
    }

    private void SortBy(BrowserSortKey key) =>
        _browser.Sort = new BrowserSort(key, _browser.Sort.Key != key || !_browser.Sort.Ascending);

    private void OnSortByName(object sender, RoutedEventArgs e) => SortBy(BrowserSortKey.Name);

    private void OnSortByDate(object sender, RoutedEventArgs e) => SortBy(BrowserSortKey.Date);

    private void OnSortBySize(object sender, RoutedEventArgs e) => SortBy(BrowserSortKey.Size);

    private void OnSortByKind(object sender, RoutedEventArgs e) => SortBy(BrowserSortKey.Kind);

    // The header and the bar at the bottom

    private void OnPickHost(object sender, RoutedEventArgs e) => _pane.IsPicking = true;

    private void OnFilterTyped(object sender, TextChangedEventArgs e) => _browser.FilterText = FilterBox.Text;

    private void OnFilterKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key is VirtualKey.Escape or VirtualKey.Enter or VirtualKey.Down)
        {
            e.Handled = true;
            FilterBox.Text = e.Key == VirtualKey.Escape ? "" : FilterBox.Text;
            TakeFocus();
        }
    }

    private void OnNoticeClosed(InfoBar sender, object args)
    {
        _pane.DismissMessage();
        TakeFocus();
    }

    private void OnReconnect(object sender, RoutedEventArgs e) => Guarded.Run(_pane.ReconnectAsync);
}
