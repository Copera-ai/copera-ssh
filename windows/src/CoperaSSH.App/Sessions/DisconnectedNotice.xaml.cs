using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Sessions;

/// <summary>Over a terminal whose connection dropped: what happened, the countdown and what can be done.</summary>
public sealed partial class DisconnectedNotice : UserControl
{
    private readonly SessionModel _session;

    internal DisconnectedNotice(SessionModel session)
    {
        _session = session;
        InitializeComponent();
    }

    internal void TakeFocus() => ReconnectButton.Focus(FocusState.Programmatic);

    internal void Refresh()
    {
        var isWorking = _session.IsReconnecting;
        Ring.IsActive = isWorking;
        WarningIcon.Visibility = Show.IfNot(isWorking);
        TitleText.Text = isWorking ? "Reconnecting…" : "Connection lost";
        DetailText.Text = _session.ReconnectCountdown is { } seconds ? $"Trying again in {seconds} s. The scrollback is kept."
            : isWorking ? "Opening a new session in this tab."
            : _session.Failure?.Detail ?? "The session ended.";
    }

    /// <summary>
    /// Never disabled: the keyboard would jump to "Close tab", under the fingers of someone who was typing in the terminal.
    /// </summary>
    private void OnReconnect(object sender, RoutedEventArgs e)
    {
        if (!_session.IsReconnecting)
        {
            _session.Reconnect();
        }
    }

    private void OnCloseTab(object sender, RoutedEventArgs e) => _session.Leave();

    private void OnHide(object sender, RoutedEventArgs e) => _session.HideDisconnected();
}
