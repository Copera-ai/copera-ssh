using System.ComponentModel;
using CoperaSSH.Api;
using CoperaSSH.App.Account;
using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using CoperaSSH.Sync;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Settings;

/// <summary>Settings › Account: who is signed in, the recovery key, and the devices.</summary>
public sealed partial class AccountCard : UserControl
{
    private readonly StackPanel _content = new() { Spacing = 16 };
    private AccountModel? _account;

    public AccountCard() => Content = _content;

    internal void Attach(AccountModel account)
    {
        _account = account;
        account.PropertyChanged += OnAccountChanged;
        Draw();
    }

    private void OnAccountChanged(object? sender, PropertyChangedEventArgs change)
    {
        switch (change.PropertyName)
        {
            case nameof(AccountModel.IsReady) when _isReady != _account!.IsReady:
                Draw();
                LoadDevices();
                break;
            case nameof(AccountModel.Devices) or nameof(AccountModel.Error):
                Draw();
                break;
            case nameof(AccountModel.IsBusy):
                IsEnabled = !_account!.IsBusy;
                break;
        }
    }

    private bool _isReady;

    /// <summary>Also each time the page is opened: another PC may have joined since.</summary>
    internal void LoadDevices()
    {
        if (_account is { IsReady: true } account)
        {
            Guarded.Run(account.LoadDevicesAsync);
        }
    }

    private void Draw()
    {
        _content.Children.Clear();
        _isReady = _account!.IsReady;
        if (_isReady && _account.User is { } user)
        {
            _content.Children.Add(AccountPanel(_account, user));
            _content.Children.Add(DevicesPanel(_account, user));
        }
        else if (_account.HasAccounts)
        {
            _content.Children.Add(Card(
                "Account",
                GateParts.Text("Your vaults are on this PC only and are not backed up. Sign in to keep them in sync across your devices, end-to-end encrypted.", "BodyTextBlockStyle"),
                Row(Action("Sign in with Copera", () => Guarded.Run(_account.OfferSignInAsync), isPrimary: true))));
        }
    }

    private static StackPanel AccountPanel(AccountModel account, ApiSession user)
    {
        var card = Card(
            "Account",
            GateParts.Text(user.Name, "BodyTextBlockStyle"),
            GateParts.Text($"{user.Email} · {user.WorkspaceName}", "SecondaryTextStyle"));
        if (account.Error is { } error)
        {
            card.Children.Add(GateParts.Text(error, "ErrorTextStyle"));
        }

        if (RecoveryNotice(account) is { } notice)
        {
            card.Children.Add(notice);
        }

        card.Children.Add(Row(
            Action("New recovery key…", () => Guarded.Run(account.ChangeRecoveryKeyAsync)),
            Action("Switch workspace…", () => Guarded.Run(() => account.SignOutAsync(signInAgain: true))),
            Action("Sign out", () => Guarded.Run(() => account.SignOutAsync()))));
        return card;
    }

    /// <summary>A change of the recovery key whose answer was lost.</summary>
    private static InfoBar? RecoveryNotice(AccountModel account)
    {
        var (text, severity) = account.Repository?.RecoveryKeyNotice switch
        {
            RecoveryKeyNotice.Unconfirmed => (RecoveryKeyChange.UnconfirmedMessage, InfoBarSeverity.Warning),
            RecoveryKeyNotice.NewKeyWorks => ("Your new recovery key works, and the previous one no longer does.", InfoBarSeverity.Success),
            RecoveryKeyNotice.PreviousKeyWorks => ("Your recovery key was not changed. Keep using the previous one.", InfoBarSeverity.Informational),
            RecoveryKeyNotice.ChangedElsewhere => ("Your recovery key was changed on another device.", InfoBarSeverity.Warning),
            _ => ("", InfoBarSeverity.Informational),
        };
        if (text.Length == 0)
        {
            return null;
        }

        var bar = new InfoBar { IsOpen = true, Message = text, Severity = severity, IsClosable = account.Repository!.RecoveryKeyNotice != RecoveryKeyNotice.Unconfirmed };
        bar.CloseButtonClick += (_, _) => Guarded.Run(account.Repository.AcknowledgeRecoveryKeyNoticeAsync);
        return bar;
    }

    private static StackPanel DevicesPanel(AccountModel account, ApiSession user)
    {
        var card = Card("Devices");
        foreach (var device in account.Devices)
        {
            var isThis = device.Id == user.DeviceId;
            var remove = Action("Remove…", () => Guarded.Run(() => account.RemoveDeviceAsync(device)));
            remove.Visibility = Show.If(!isThis);
            AutomationProperties.SetName(remove, $"Remove {device.Name}");
            var text = new StackPanel
            {
                VerticalAlignment = VerticalAlignment.Center,
                Children =
                {
                    GateParts.Text(isThis ? $"{device.Name} (this PC)" : device.Name, "BodyTextBlockStyle"),
                    GateParts.Text(DeviceText.Describe(device, DateTimeOffset.Now), "SecondaryTextStyle"),
                },
            };
            Grid.SetColumn(text, 1);
            Grid.SetColumn(remove, 2);
            card.Children.Add(new Grid
            {
                ColumnSpacing = 12,
                ColumnDefinitions =
                {
                    new ColumnDefinition { Width = GridLength.Auto }, new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto },
                },
                Children = { new FontIcon { Glyph = Glyphs.ThisPc, FontSize = 20 }, text, remove },
            });
        }

        card.Children.Add(Row(Action("Approve a new device…", () => Guarded.Run(account.CheckPairingRequestsAsync))));
        return card;
    }

    private static StackPanel Card(string title, params IEnumerable<UIElement> children)
    {
        var card = new StackPanel { Style = (Style)Application.Current.Resources["PanelCardStyle"] };
        card.Children.Add(GateParts.Text(title, "BodyStrongTextBlockStyle"));
        foreach (var child in children)
        {
            card.Children.Add(child);
        }

        return card;
    }

    private static StackPanel Row(params IEnumerable<UIElement> buttons)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var button in buttons)
        {
            row.Children.Add(button);
        }

        return row;
    }

    private static Button Action(string text, Action action, bool isPrimary = false)
    {
        var button = GateParts.Button(text, null, action, isPrimary);
        button.HorizontalAlignment = HorizontalAlignment.Left;
        return button;
    }
}
