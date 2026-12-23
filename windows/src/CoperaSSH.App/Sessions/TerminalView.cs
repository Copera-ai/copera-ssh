using CoperaSSH.App.Controls;
using CoperaSSH.App.Vaults;
using CoperaSSH.Desktop;
using CoperaSSH.Terminal;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.System;

namespace CoperaSSH.App.Sessions;

/// <summary>The browser control with the terminal page of one session. It lives as long as the tab.</summary>
public sealed partial class TerminalView : UserControl
{
    private const int MaxReloads = 3;

    private readonly SessionModel _session;
    private readonly MainModel _main;
    private const int FocusAttempts = 6;
    private static readonly TimeSpan FocusDelay = TimeSpan.FromMilliseconds(40);

    private readonly WebView2 _web = new();
    private int _reloads;
    private bool _wantsFocus;
    private bool _isClosed;

    internal TerminalView(MainModel main, SessionModel session, Func<Task<CoreWebView2Environment>> environment)
    {
        (_main, _session) = (main, session);
        AutomationProperties.SetName(_web, "Terminal");
        Content = new Border { Child = _web, Padding = new Thickness(12, 8, 0, 0) };
        ShowAppearance();
        var bridge = session.Terminal;
        session.ConnectPage(json => _web.CoreWebView2?.PostWebMessageAsJson(json));
        bridge.Ready += () =>
        {
            if (_wantsFocus)
            {
                FocusTerminal();
            }
        };
        bridge.CopyRequested += main.Services.Shell.CopyText;
        bridge.PasteRequested += Paste;
        bridge.LinkActivated += uri => Guarded.Run(async () => await Launcher.LaunchUriAsync(uri));
        bridge.MenuRequested += ShowMenu;
        bridge.Bell += () => Native.MessageBeep(0);
        // Once more through the queue: the shortcut may close this very control.
        bridge.ShortcutPressed += shortcut => DispatcherQueue.TryEnqueue(() => AppCommands.Run(main, shortcut));
        Guarded.Run(() => LoadAsync(environment));
    }

    internal void ShowAppearance()
    {
        var background = ThemeBox.Brush(_session.Appearance.Theme.Background);
        ((Border)Content).Background = background;
        _web.DefaultBackgroundColor = background.Color;
    }

    /// <summary>Gives the terminal the keyboard, as soon as it can take it.</summary>
    internal void FocusTerminal()
    {
        _wantsFocus = !_session.Terminal.IsReady;
        if (!_wantsFocus)
        {
            Guarded.Run(FocusPageAsync);
        }
    }

    /// <summary>
    /// A web view that was just shown refuses the keyboard for a moment, while WinUI believes that it has it. So the page is
    /// asked, and it is tried again unless the user went somewhere else.
    /// </summary>
    private async Task FocusPageAsync()
    {
        for (var attempt = 0; attempt < FocusAttempts; attempt++)
        {
            if (_web.FocusState != FocusState.Unfocused)
            {
                IsTabStop = true; // Focusing what already counts as focused does nothing: leave it first.
                Focus(FocusState.Programmatic);
                IsTabStop = false;
            }

            _web.Focus(FocusState.Programmatic);
            _session.Terminal.Focus();
            await Task.Delay(FocusDelay);
            if (_isClosed || _web.FocusState == FocusState.Unfocused || _web.CoreWebView2 is not { } core
                || await core.ExecuteScriptAsync("document.hasFocus()") == "true")
            {
                return;
            }
        }
    }

    internal void Close()
    {
        _isClosed = true;
        _web.Close();
    }

    private async Task LoadAsync(Func<Task<CoreWebView2Environment>> environment)
    {
        await _web.EnsureCoreWebView2Async(await environment());
        var core = _web.CoreWebView2;
        var settings = core.Settings;
        settings.AreBrowserAcceleratorKeysEnabled = settings.AreDefaultContextMenusEnabled = settings.AreDefaultScriptDialogsEnabled = false;
        settings.AreDevToolsEnabled = settings.AreHostObjectsAllowed = settings.IsStatusBarEnabled = settings.IsZoomControlEnabled = false;
        settings.IsPinchZoomEnabled = settings.IsSwipeNavigationEnabled = false;
        settings.IsPasswordAutosaveEnabled = settings.IsGeneralAutofillEnabled = false;
        core.SetVirtualHostNameToFolderMapping(TerminalPage.HostName, TerminalPage.Folder, CoreWebView2HostResourceAccessKind.Deny);
        core.NavigationStarting += (_, e) => e.Cancel = !TerminalPage.IsPage(e.Uri);
        core.NewWindowRequested += (_, e) => e.Handled = true;
        core.DownloadStarting += (_, e) => e.Cancel = true;
        core.PermissionRequested += (_, e) => e.State = CoreWebView2PermissionState.Deny;
        core.WebMessageReceived += (_, e) =>
        {
            if (TerminalPage.IsPage(e.Source))
            {
                _session.Terminal.Receive(e.WebMessageAsJson);
            }
        };
        core.ProcessFailed += (_, e) =>
        {
            // The session goes on; the page says hello again and gets what comes next. Not for ever, if it fails at once.
            if (e.ProcessFailedKind == CoreWebView2ProcessFailedKind.RenderProcessExited && _reloads++ < MaxReloads)
            {
                core.Reload();
            }
        };
        core.Navigate(TerminalPage.Address.AbsoluteUri);
    }

    private void Paste() => Guarded.Run(async () =>
    {
        var content = Clipboard.GetContent();
        if (content.Contains(StandardDataFormats.Text))
        {
            _session.Terminal.Paste(await content.GetTextAsync());
        }
    });

    private void ShowMenu(TerminalMenuRequest request)
    {
        var bridge = _session.Terminal;
        var menu = new MenuFlyout();
        var copy = CardMenus.Item("Copy", Glyphs.Copy, bridge.CopySelection);
        copy.IsEnabled = request.HasSelection;
        copy.KeyboardAcceleratorTextOverride = "Ctrl+Shift+C";
        var paste = CardMenus.Item("Paste", Glyphs.Paste, Paste);
        paste.KeyboardAcceleratorTextOverride = "Ctrl+V";
        var clear = CardMenus.Item("Clear", null, bridge.Clear);
        clear.KeyboardAcceleratorTextOverride = "Ctrl+Shift+K";
        menu.Items.Add(copy);
        menu.Items.Add(paste);
        menu.Items.Add(CardMenus.Item("Select all", null, bridge.SelectAll));
        menu.Items.Add(clear);
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(CardMenus.Item("Duplicate tab", null, () => _main.DuplicateTab(_session.TabId)));
        menu.Items.Add(CardMenus.Item("Close tab", null, () => _main.CloseTab(_session.TabId)));
        menu.Closed += (_, _) => FocusTerminal();
        menu.ShowAt(_web, new Point(request.X, request.Y));
    }
}
