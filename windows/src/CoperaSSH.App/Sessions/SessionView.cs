using System.ComponentModel;
using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;

namespace CoperaSSH.App.Sessions;

/// <summary>
/// A session tab: the connecting screen until there is a shell, then the terminal, with a notice when the connection drops
/// and the connecting screen over it again when a reconnect needs an answer.
/// </summary>
public sealed partial class SessionView : UserControl
{
    private readonly SessionModel _session;
    private readonly TerminalView _terminal;
    private readonly ConnectingView _connecting;
    private readonly DisconnectedNotice _notice;

    internal SessionView(MainModel main, SessionModel session, Func<Task<CoreWebView2Environment>> environment)
    {
        _session = session;
        _terminal = new TerminalView(main, session, environment);
        _connecting = new ConnectingView(main, session);
        _notice = new DisconnectedNotice(session);
        Content = new Grid { Children = { _terminal, _connecting, _notice } };
        session.PropertyChanged += OnSessionChanged;
        Refresh();
    }

    /// <summary>Puts the keyboard where the user needs it.</summary>
    internal void TakeFocus()
    {
        if (_session.ShowsConnecting)
        {
            _connecting.TakeFocus();
        }
        else if (_session.ShowsDisconnected)
        {
            _notice.TakeFocus();
        }
        else
        {
            _terminal.FocusTerminal();
        }
    }

    internal void Close()
    {
        _session.PropertyChanged -= OnSessionChanged;
        _connecting.Close();
        _terminal.Close();
    }

    private void OnSessionChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (string.IsNullOrEmpty(change.PropertyName))
        {
            Refresh();
        }
    }

    private void Refresh()
    {
        var (connecting, notice) = (_connecting.Visibility, _notice.Visibility);
        _connecting.Visibility = Show.If(_session.ShowsConnecting);
        _notice.Visibility = Show.If(_session.ShowsDisconnected);
        _notice.Refresh();
        _terminal.ShowAppearance();
        var isOnScreen = Visibility == Visibility.Visible && IsLoaded;
        if (isOnScreen && (connecting, notice) != (_connecting.Visibility, _notice.Visibility))
        {
            TakeFocus();
        }
    }
}
