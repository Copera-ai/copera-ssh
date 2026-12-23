using System.ComponentModel;
using CoperaSSH.App.Controls;
using CoperaSSH.App.Sessions;
using CoperaSSH.Desktop;
using CoperaSSH.Sftp;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Sftp;

/// <summary>One of the two panes: nothing yet, the choice of a host, the connecting screen, or files.</summary>
internal sealed partial class PaneView : UserControl
{
    private readonly MainModel _main;
    private readonly SftpPane _pane;
    private object? _shown;

    /// <summary>The keyboard was here before the content changed. It may change again before it can take it back.</summary>
    private bool _wantsFocus;

    public PaneView(MainModel main, SftpPane pane)
    {
        (_main, _pane) = (main, pane);
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        VerticalContentAlignment = VerticalAlignment.Stretch;
        AutomationProperties.SetName(this, pane.IsLeft ? "Left pane" : "Right pane");
        pane.PropertyChanged += OnPaneChanged;
        Refresh();
    }

    public void TakeFocus()
    {
        switch (Content)
        {
            case BrowserView browser:
                browser.TakeFocus();
                break;
            case ConnectingView connecting:
                connecting.TakeFocus();
                break;
            case HostPicker picker:
                picker.TakeFocus();
                break;
            case StackPanel empty:
                empty.Children.OfType<StackPanel>().First().Children.OfType<Button>().First().Focus(FocusState.Programmatic);
                break;
        }
    }

    private void OnPaneChanged(object? sender, PropertyChangedEventArgs change) => Refresh();

    private void Refresh()
    {
        object shown = _pane.IsPicking ? nameof(SftpPane.IsPicking) : _pane.Browser ?? (object?)_pane.Connection ?? "";
        if (Equals(shown, _shown))
        {
            (Content as BrowserView)?.ShowState();
            return;
        }

        _wantsFocus |= VisualTree.HasFocus(this);
        (Content as BrowserView)?.Close();
        (Content as ConnectingView)?.Close();
        _shown = shown;
        var content = shown switch
        {
            BrowserModel browser => (FrameworkElement)new BrowserView(_main.Sftp, _pane, browser),
            IConnectionScreen connection => new ConnectingView(_main, connection),
            nameof(SftpPane.IsPicking) => new HostPicker(_main.Sftp, _pane),
            _ => MakeEmpty(),
        };
        content.Loaded += (_, _) =>
        {
            if (_wantsFocus && Content == content)
            {
                _wantsFocus = false;
                TakeFocus();
            }
        };
        Content = content;
    }

    private StackPanel MakeEmpty()
    {
        var choose = new Button { Content = "Choose host" };
        choose.Click += (_, _) => _pane.IsPicking = true;
        var local = new Button { Content = "This PC" };
        local.Click += (_, _) => Guarded.Run(_pane.OpenLocalAsync);
        return new StackPanel
        {
            VerticalAlignment = VerticalAlignment.Center,
            Padding = new Thickness(24),
            Spacing = 12,
            Children =
            {
                new FontIcon { Glyph = Glyphs.Folder, FontSize = 40, Style = Resource("FileIconStyle") },
                new TextBlock { Text = "Browse a host", HorizontalAlignment = HorizontalAlignment.Center, Style = Resource("SubtitleTextBlockStyle") },
                new TextBlock
                {
                    Text = "Pick a saved host to browse its files over SFTP, or open the files of this PC.",
                    HorizontalAlignment = HorizontalAlignment.Center,
                    TextAlignment = TextAlignment.Center,
                    TextWrapping = TextWrapping.Wrap,
                    Style = Resource("SecondaryTextStyle"),
                },
                new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Spacing = 8,
                    Children = { choose, local },
                },
            },
        };
    }

    private static Style Resource(string key) => (Style)Application.Current.Resources[key];
}
