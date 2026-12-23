using CoperaSSH.App.Sessions;
using CoperaSSH.App.Sftp;
using CoperaSSH.App.Vaults;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.Web.WebView2.Core;

namespace CoperaSSH.App;

// The page of each tab. Pages stay loaded while their tab is open: a terminal must not lose what it shows.
public sealed partial class MainWindow
{
    private readonly Dictionary<Guid, UserControl> _pages = [];
    private Task<CoreWebView2Environment>? _webEnvironment;
    private bool _isFocusingTerminal;

    /// <summary>One browser for all terminals, started with the first one.</summary>
    private Task<CoreWebView2Environment> WebEnvironmentAsync()
    {
        if (_webEnvironment is null or { IsFaulted: true })
        {
            _webEnvironment = CoreWebView2Environment.CreateWithOptionsAsync(null, _paths.WebView, new CoreWebView2EnvironmentOptions()).AsTask();
        }

        return _webEnvironment;
    }

    private void ShowPage(TabSelection selection)
    {
        foreach (var (id, page) in _pages.Where(entry => !IsFor(entry.Value, _model.Tabs.Find(entry.Key))).ToList())
        {
            (page as SessionView)?.Close();
            _pages.Remove(id);
            Pages.Children.Remove(page);
        }

        UIElement? current = selection.Kind switch
        {
            TabKind.Vaults => _vaultsView,
            TabKind.Sftp => _sftpView,
            _ => PageOf(selection.SessionId),
        };
        var isNew = current is not null && current.Visibility != Visibility.Visible;
        if (current is not null && !Pages.Children.Contains(current))
        {
            Pages.Children.Add(current);
            isNew = true;
        }

        foreach (var page in Pages.Children)
        {
            page.Visibility = page == current ? Visibility.Visible : Visibility.Collapsed;
        }

        if (isNew)
        {
            if (current is SessionView)
            {
                FocusTerminal();
            }
            else
            {
                DispatcherQueue.TryEnqueue(() => TakeFocus(current!));
            }
        }

        Title = _model.Tabs.SelectedTab is { } tab ? $"{tab.DisplayTitle} - {AppBrand.Name}" : AppBrand.Name;
    }

    /// <summary>
    /// A terminal wants the keyboard whenever nothing else needs it: after a click on its tab, which otherwise keeps it, and
    /// after a question. Moving along the tabs with the arrow keys leaves it on the tabs.
    /// </summary>
    private void KeepKeyboardInTerminal()
    {
        TabStrip.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, e) =>
        {
            if (e.GetCurrentPoint(TabStrip).Properties.PointerUpdateKind == PointerUpdateKind.LeftButtonReleased)
            {
                FocusTerminal();
            }
        }), handledEventsToo: true);
        _dialogs.AllClosed += (_, _) => FocusTerminal();
    }

    /// <summary>Once, when the click that led here is over: taking turns with the tab confuses the web view.</summary>
    private void FocusTerminal()
    {
        if (_isFocusingTerminal)
        {
            return;
        }

        _isFocusingTerminal = DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            _isFocusingTerminal = false;
            if (!_isGateShown)
            {
                Pages.Children.OfType<SessionView>().FirstOrDefault(page => page.Visibility == Visibility.Visible)?.TakeFocus();
            }
        });
    }

    private static void TakeFocus(UIElement page)
    {
        switch (page)
        {
            case SftpView sftp:
                sftp.TakeFocus();
                break;
            case VaultsView vaults:
                vaults.FocusSearch();
                break;
            case NewTabView newTab:
                newTab.TakeFocus();
                break;
        }
    }

    /// <summary>A New-tab page turns into a session in place, and a session's tab can go.</summary>
    private static bool IsFor(UserControl page, SessionTab? tab) => tab is not null && tab.IsNewTabPage == page is NewTabView;

    private UserControl? PageOf(Guid id)
    {
        if (_pages.TryGetValue(id, out var page))
        {
            return page;
        }

        if (_model.Tabs.Find(id) is { IsNewTabPage: true })
        {
            return _pages[id] = new NewTabView(new NewTabModel(_model, id));
        }

        // Tells once more when the session is there.
        return _model.Sessions.Find(id) is { } session ? _pages[id] = new SessionView(_model, session, WebEnvironmentAsync) : null;
    }
}
