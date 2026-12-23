using System.ComponentModel;
using CoperaSSH.App.Account;
using CoperaSSH.App.Controls;
using CoperaSSH.App.Sharing;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App;

// The account screens over the app, and what the account has to say.
public sealed partial class MainWindow
{
    private static readonly TimeSpan NoticeTime = TimeSpan.FromSeconds(4);

    private readonly DispatcherTimer _noticeTimer = new() { Interval = NoticeTime };
    private bool _isGateShown;
    private DateTime? _triedMoveAt;
    private AccountScreen _shownScreen;

    private void AddAccount()
    {
        Grid.SetRowSpan(_gate, 3);
        _gate.Visibility = Visibility.Collapsed;
        Root.Children.Insert(Root.Children.IndexOf(NoticeBar), _gate);
        _noticeTimer.Tick += (_, _) => _model.Account.Notice = null;
        NoticeBar.CloseButtonClick += (_, _) => _model.Account.Notice = null;
        StoppedMoveBar.CloseButtonClick += (_, _) => _model.Sharing.StoppedMove = null;
        _model.Account.PropertyChanged += OnAccountChanged;
        _model.Sharing.PropertyChanged += (_, change) =>
        {
            if (change.PropertyName == nameof(SharingModel.Verification) && _model.Sharing.Verification is { } verification)
            {
                Guarded.Run(() => _dialogs.ShowAsync(new VerificationDialog(_model.Sharing, verification)));
            }
            else if (change.PropertyName == nameof(SharingModel.StoppedMove))
            {
                StoppedMoveBar.Message = _model.Sharing.StoppedMove;
                StoppedMoveBar.IsOpen = _model.Sharing.StoppedMove is not null;
                ShowBars();
            }
            else if (change.PropertyName == nameof(SharingModel.Held))
            {
                ShowMoveMessage(); // The reason comes from there.
            }
        };
        ShowGate();
    }

    private void OnAccountChanged(object? sender, PropertyChangedEventArgs change)
    {
        switch (change.PropertyName)
        {
            case nameof(AccountModel.Screen):
                if (_shownScreen == AccountScreen.WaitingForBrowser)
                {
                    BringToFront(); // The browser is in front.
                }

                _shownScreen = _model.Account.Screen;
                ShowGate();
                break;
            case nameof(AccountModel.Notice):
                ShowNotice();
                break;
            case nameof(AccountModel.MoveProblem):
                ShowMoveProblem();
                break;
            case nameof(AccountModel.Approval) when _model.Account.Approval is { } approval:
                Guarded.Run(() => _dialogs.ShowAsync(new ApprovalDialog(_model.Account, approval)));
                break;
        }
    }

    private void ShowMoveProblem()
    {
        if (_model.Account.MoveProblem is not { } problem)
        {
            MoveBar.IsOpen = false;
            _triedMoveAt = null;
            ShowBars();
            return;
        }

        MoveBar.Title = AccountText.MoveTitle(problem);
        ShowMoveMessage();
        var retry = GateParts.BarButton(AccountText.MoveButton(problem), () => Guarded.Run(RetryMoveAsync));
        var there = AccountText.MoveAlternative(problem) is { } alternative
            ? GateParts.BarButton(alternative, () => Guarded.Run(() => _model.Account.RetryMoveAsync(isThere: true)))
            : null;
        MoveBar.ActionButton = there is null ? retry : null;
        MoveBar.Content = there is null ? null : new StackPanel
        {
            Children = { retry, there },
            Margin = new Thickness(0, 0, 0, 16), // The bar leaves no space below its content.
            Orientation = Orientation.Horizontal,
            Spacing = 8,
        };
        MoveBar.IsOpen = true;
        ShowBars();
    }

    private void ShowMoveMessage()
    {
        if (_model.Account.MoveProblem is { } problem)
        {
            MoveBar.Message = AccountText.MoveMessage(problem, _model.Sharing.RefusalOf(problem), _triedMoveAt);
        }
    }

    private async Task RetryMoveAsync()
    {
        await _model.Account.RetryMoveAsync();
        if (_model.Account.MoveProblem is { Question: null })
        {
            _triedMoveAt = DateTime.Now;
            ShowMoveMessage();
        }
    }

    /// <summary>The row below the pages: gone while no bar is open, as its margin would stay.</summary>
    private void ShowBars() => Bars.Visibility = Show.If(MoveBar.IsOpen || StoppedMoveBar.IsOpen);

    private void ShowGate()
    {
        var isShown = _model.Account.Screen != AccountScreen.None;
        _gate.Refresh();
        if (isShown == _isGateShown)
        {
            return;
        }

        _isGateShown = isShown;
        _gate.Visibility = Show.If(isShown);
        TabStrip.Visibility = Pages.Visibility = Show.If(!isShown);
        SetTitleBar(isShown ? _gate.TitleBar : DragRegion);
        if (!isShown)
        {
            // Later than the focus that Windows moves by itself when the gate goes away.
            DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, _vaultsView.FocusSearch);
        }
    }

    private void ShowNotice()
    {
        _noticeTimer.Stop();
        NoticeBar.IsOpen = _model.Account.Notice is not null;
        if (_model.Account.Notice is { } notice)
        {
            NoticeBar.Message = notice;
            _noticeTimer.Start();
        }
    }
}
