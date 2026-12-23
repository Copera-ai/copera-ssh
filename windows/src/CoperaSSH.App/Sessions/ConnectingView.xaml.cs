using System.ComponentModel;
using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Sessions;

/// <summary>The connecting screen: how far it got, then the current question or what went wrong, and the log.</summary>
public sealed partial class ConnectingView : UserControl
{
    private readonly MainModel _main;
    private readonly IConnectionScreen _session;
    private object? _shown;
    private bool _wasExplained;

    internal ConnectingView(MainModel main, IConnectionScreen session)
    {
        (_main, _session) = (main, session);
        InitializeComponent();
        if (session is SftpConnector)
        {
            Track.LastGlyph = Glyphs.Folder;
            Root.Background = null; // There is no terminal behind it to cover.
        }

        session.PropertyChanged += OnSessionChanged;
        Loaded += (_, _) => TakeFocus();
        Refresh();
    }

    internal void Close() => _session.PropertyChanged -= OnSessionChanged;

    /// <summary>To the question, or to the screen itself, so that the keyboard never ends up on the tabs.</summary>
    internal void TakeFocus()
    {
        if (Question.Content is not QuestionPanel panel || !panel.TakeFocus())
        {
            Focus(FocusState.Programmatic);
        }
    }

    private void OnSessionChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (change.PropertyName == nameof(IConnectionScreen.LogLines))
        {
            ShowLog();
        }
        else
        {
            Refresh();
        }
    }

    private void Refresh()
    {
        TitleText.Text = _session.Title;
        EndpointText.Text = _session.Endpoint;
        Track.Show(_session.Track);
        RetryText.Visibility = Show.If(_session.ReconnectCountdown is not null);
        RetryText.Text = $"Trying again in {_session.ReconnectCountdown} s.";

        // Built again only for something else to say, so that nothing being typed is lost.
        object current = _session.NeedsUsername ? nameof(IConnectionScreen.NeedsUsername)
            : _session.HostKeyChange ?? _session.Failure ?? (object?)_session.Prompts.Pending ?? "";
        if (!ReferenceEquals(current, _shown) && !Equals(current, _shown))
        {
            _shown = current;
            var panel = QuestionPanels.For(_main, _session);
            var hadFocus = VisualTree.HasFocus(this);
            panel.Loaded += (_, _) =>
            {
                if (hadFocus || VisualTree.HasFocus(this))
                {
                    TakeFocus();
                }
            };
            if (hadFocus)
            {
                Focus(FocusState.Programmatic); // The old question goes; do not lose the keyboard with it.
            }

            Question.Content = panel;
        }

        // A failure shows its log without being asked, once.
        if (_session.ShowsConnecting && _session.Failure is not null && !_wasExplained && _session.HostKeyChange is null && _session.LogLines.Count > 0)
        {
            _wasExplained = true;
            LogButton.IsChecked = true;
        }

        ShowLog();
    }

    private void ShowLog()
    {
        var isOn = LogButton.IsChecked == true;
        LogButton.Content = isOn ? "Hide log" : "Show log";
        LogCard.Visibility = CopyLogButton.Visibility = Show.If(isOn);
        if (isOn)
        {
            LogText.Text = _session.LogLines.Count == 0 ? "Nothing yet." : string.Join('\n', _session.LogLines);
            LogScroller.UpdateLayout();
            LogScroller.ChangeView(null, LogScroller.ScrollableHeight, null, disableAnimation: true);
        }
    }

    private void OnToggleLog(object sender, RoutedEventArgs e) => ShowLog();

    private void OnCopyLog(object sender, RoutedEventArgs e) => _main.Services.Shell.CopyText(string.Join('\n', _session.LogLines));
}
