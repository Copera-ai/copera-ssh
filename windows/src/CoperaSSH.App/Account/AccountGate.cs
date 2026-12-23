using System.ComponentModel;
using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.Sync;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.System;

namespace CoperaSSH.App.Account;

/// <summary>The account screens, shown instead of the app: one card in the middle of the window.</summary>
internal sealed partial class AccountGate : UserControl
{
    private const double NarrowCard = 420;
    private const double WideCard = 500;

    private readonly AccountModel _account;
    private readonly StackPanel _content = new() { Spacing = 12 };
    private readonly TextBlock _error = GateParts.Text("", "ErrorTextStyle");
    private readonly Border _card;
    private AccountScreen _shown = AccountScreen.None;
    private Control? _first;
    private Control? _last;

    public AccountGate(AccountModel account)
    {
        _account = account;
        _card = new Border
        {
            Style = (Style)Application.Current.Resources["GateCardStyle"], Child = _content, Margin = new Thickness(24),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
        TitleBar = new Grid { Height = 48, Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
        TitleBar.Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 12, Padding = new Thickness(16, 0, 0, 0),
            Children =
            {
                new Image { Source = new BitmapImage(new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico"))) { DecodePixelWidth = 32 }, Width = 16 },
                new TextBlock { Text = AppBrand.Name, VerticalAlignment = VerticalAlignment.Center, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] },
            },
        });
        var scroll = new ScrollViewer { Content = _card };
        Grid.SetRow(scroll, 1);
        Content = new Grid
        {
            RowDefinitions = { new RowDefinition { Height = GridLength.Auto }, new RowDefinition() },
            Children = { TitleBar, scroll },
        };
        account.PropertyChanged += OnAccountChanged;
    }

    /// <summary>To move the window by.</summary>
    public Grid TitleBar { get; }

    /// <summary>Draws the current screen and gives it the keyboard.</summary>
    public void Refresh()
    {
        if (_account.Screen == _shown)
        {
            return;
        }

        _shown = _account.Screen;
        Draw();
    }

    private void OnAccountChanged(object? sender, PropertyChangedEventArgs change)
    {
        switch (change.PropertyName)
        {
            case nameof(AccountModel.Pairing) when _shown == AccountScreen.Pairing:
                Draw();
                break;
            case nameof(AccountModel.Error):
                ShowError();
                break;
            case nameof(AccountModel.IsBusy):
                SetEnabled(!_account.IsBusy || _shown == AccountScreen.Loading);
                break;
        }
    }

    /// <summary>Disabling takes the keyboard away from what the user was in: a wrong key can be typed over at once.</summary>
    private void SetEnabled(bool isEnabled)
    {
        if (!isEnabled && IsEnabled && VisualTree.HasFocus(this))
        {
            _last = FocusManager.GetFocusedElement(XamlRoot) as Control;
        }

        IsEnabled = isEnabled;
        if (isEnabled && _last is { IsLoaded: true } last)
        {
            last.Focus(FocusState.Programmatic);
            (last as TextBox)?.SelectAll();
            _last = null;
        }
    }

    private void ShowError()
    {
        _error.Text = _account.Error ?? "";
        _error.Visibility = Show.IfText(_account.Error);
    }

    private void Draw()
    {
        _content.Children.Clear();
        _first = null;
        _card.Width = _shown == AccountScreen.RecoveryKey ? WideCard : NarrowCard;
        switch (_shown)
        {
            case AccountScreen.Loading:
                Add(GateParts.Waiting("Opening your vaults…"));
                if (_account.User is not null)
                {
                    AddSignOut(); // Without a connection the first sync may take long.
                }

                break;
            case AccountScreen.Welcome:
                DrawWelcome();
                break;
            case AccountScreen.SignIn:
                DrawSignIn();
                break;
            case AccountScreen.WaitingForBrowser:
                Header(Glyphs.Globe, "Waiting for your browser…", $"Finish signing in to Copera in your browser and choose a workspace. {AppBrand.Name} goes on by itself.");
                Add(new ProgressBar { IsIndeterminate = true });
                AddButton("Cancel", _account.CancelBrowser);
                break;
            case AccountScreen.ConfirmSwitch:
                Header(Glyphs.Warning, "Changes would be lost", _account.PendingSwitch?.Message ?? "");
                AddError();
                AddButton("Keep them and cancel", () => Guarded.Run(_account.CancelSwitchAsync), isPrimary: true);
                AddButton("Delete them and continue", () => Guarded.Run(_account.ContinueSwitchAsync));
                break;
            case AccountScreen.RecoveryIntro:
                Header(
                    Glyphs.Key, "Create your recovery key",
                    "Your vaults are encrypted on this PC before they are synced. The recovery key is the only way back in if you lose every "
                    + "device you are signed in on. Nobody, including us, can reset it for you.");
                AddError();
                AddButton("Create recovery key", () => Guarded.Run(_account.CreateRecoveryKeyAsync), isPrimary: true);
                AddSignOut();
                break;
            case AccountScreen.RecoveryKey:
                DrawRecoveryKey();
                break;
            case AccountScreen.RecoveryConfirm:
                DrawRecoveryConfirm();
                break;
            case AccountScreen.Pairing:
                DrawPairing();
                break;
            case AccountScreen.EnterRecoveryKey:
                DrawEnterRecoveryKey();
                break;
            case AccountScreen.CacheProblem:
                Header(Glyphs.Warning, "Your vaults could not be opened", $"{_account.CacheProblem?.Message} Nothing was deleted yet.");
                AddError();
                AddButton("Try again", () => Guarded.Run(_account.RetryCacheAsync), isPrimary: true);
                AddButton("Sign out…", () => Guarded.Run(_account.DeleteCacheAsync));
                Add(GateParts.Link("Back", _account.LeaveSignIn));
                break;
            case AccountScreen.LocalProblem:
                Header(Glyphs.Warning, "Your vaults could not be opened", $"{_account.LocalProblem?.Message} Nothing was deleted.");
                AddError();
                AddButton("Try again", () => Guarded.Run(_account.RetryLocalAsync), isPrimary: true);
                AddButton("Sign in to an account", () => Guarded.Run(_account.OfferSignInAsync));
                AddButton("Start over…", () => Guarded.Run(_account.StartOverAsync));
                break;
        }

        ShowError();
        if (_first is { } first)
        {
            DispatcherQueue.TryEnqueue(() => first.Focus(FocusState.Programmatic));
        }
    }

    private void DrawWelcome()
    {
        Header(
            Glyphs.Shield, $"Welcome to {AppBrand.Name}",
            "Sign in to keep your hosts, keys and vaults in sync across your devices, end-to-end encrypted.");
        AddError();
        AddSignIn();
        AddButton("Use without an account", () => Guarded.Run(_account.UseLocalOnlyAsync));
        Add(GateParts.Text("Without an account your vaults stay on this PC only and are not backed up. You can sign in later from Settings.", "SecondaryTextStyle"));
    }

    private void DrawSignIn()
    {
        var user = _account.User;
        Header(
            Glyphs.Person, user is null ? "Sign in" : "Sign in again",
            user is null
                ? "Use your Copera account. You choose the workspace in your browser."
                : $"Your sign-in to {user.WorkspaceName} ended. Sign in as {user.Email} to go on where you were.");
        if (_account.MovesLocalItems)
        {
            Add(new InfoBar
            {
                IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Informational,
                Message = "What is on this PC moves into your account once you are signed in.",
            });
        }

        AddError();
        AddSignIn();
        Add(GateParts.Link("Back", _account.LeaveSignIn));
    }

    private void DrawRecoveryKey()
    {
        var key = _account.Recovery!.RecoveryKey;
        Header(
            Glyphs.Key, "Save your recovery key",
            "Store it somewhere safe and offline, such as a password manager or a printed copy. It is shown only once.");
        Add(new RecoveryKeyGrid(key));
        Add(RecoveryKeyGrid.Actions(_account, key));
        AddError();
        var saved = new CheckBox { Content = "I saved it somewhere safe" };
        Add(saved);
        var next = AddButton("Continue", () => _account.ConfirmRecoveryKey(true), isPrimary: true);
        next.IsEnabled = false;
        saved.Click += (_, _) => next.IsEnabled = saved.IsChecked == true;
        _first = saved;
        AddSignOut();
    }

    private void DrawRecoveryConfirm()
    {
        Header(Glyphs.Key, "Confirm your recovery key", "Type these groups from the key you saved, to make sure you can read it back.");
        var fields = _account.Recovery!.GroupsToConfirm.ToDictionary(index => index, index => new TextBox
        {
            Header = new TextBlock { Text = $"Group {index + 1}", FontFamily = FontFamily.XamlAutoFontFamily }, PlaceholderText = "XXXX", MaxLength = 4, CharacterCasing = CharacterCasing.Upper, IsSpellCheckEnabled = false,
            FontFamily = new FontFamily("Cascadia Mono, Consolas"),
        });
        var finish = GateParts.Button("Finish setup", null, Submit, isPrimary: true);
        finish.IsEnabled = false;
        foreach (var (index, field) in fields)
        {
            AutomationProperties.SetName(field, $"Group {index + 1}");
            Add(field);
            field.TextChanged += (_, _) => finish.IsEnabled = IsComplete();
            OnEnter(field, Submit);
        }

        AddError();
        Add(finish);
        Add(GateParts.Link("Show the key again", () => _account.ConfirmRecoveryKey(false)));
        _first = fields.Values.FirstOrDefault();

        bool IsComplete() => fields.Values.All(field => field.Text.NonBlank() is not null);

        void Submit()
        {
            if (IsComplete())
            {
                Guarded.Run(() => _account.FinishSetupAsync(fields.ToDictionary(pair => pair.Key, pair => pair.Value.Text)));
            }
        }
    }

    private void DrawPairing()
    {
        Header(
            Glyphs.Devices, "Approve this PC",
            "Your account is already set up on another device. Approve this PC from there, or unlock it with your recovery key.");
        AddError();
        switch (_account.Pairing)
        {
            case PairingState.Waiting:
                Add(GateParts.Waiting($"Open {AppBrand.Name} on a device where you are signed in. It will ask to approve this PC."));
                AddButton("Cancel", () => Guarded.Run(_account.CancelPairingAsync));
                break;
            case PairingState.ShowCode code:
                Add(GateParts.Code(code.Code));
                Add(GateParts.Text("Check that the numbers match on your other device."));
                AddButton("Cancel", () => Guarded.Run(_account.CancelPairingAsync));
                break;
            case PairingState.Approved:
                Add(GateParts.Waiting("This PC is approved. Opening your vaults…"));
                break;
            default:
                if (_account.Pairing is PairingState.Failed failure)
                {
                    Add(GateParts.Text(failure.Message, "ErrorTextStyle"));
                }

                AddButton(
                    _account.Pairing is null ? "Approve from another device" : "Try again", _account.StartPairing, isPrimary: true);
                AddButton("Use recovery key", () => Guarded.Run(() => _account.UseRecoveryKeyAsync(true)));
                break;
        }

        AddSignOut();
    }

    private void DrawEnterRecoveryKey()
    {
        Header(Glyphs.Key, "Use your recovery key", "Enter the 13 groups of your recovery key. Dashes and spaces are optional.");
        var field = new TextBox
        {
            PlaceholderText = "XXXX-XXXX-XXXX-…", TextWrapping = TextWrapping.Wrap, IsSpellCheckEnabled = false,
            FontFamily = new FontFamily("Cascadia Mono, Consolas"), MinHeight = 64,
        };
        AutomationProperties.SetName(field, "Recovery key");
        Add(field);
        AddError();
        var unlock = AddButton("Unlock this PC", Submit, isPrimary: true);
        unlock.IsEnabled = false;
        field.TextChanged += (_, _) => unlock.IsEnabled = field.Text.NonBlank() is not null;
        OnEnter(field, Submit);
        Add(GateParts.Link("Approve from another device instead", () => Guarded.Run(() => _account.UseRecoveryKeyAsync(false))));
        _first = field;

        void Submit()
        {
            if (field.Text.NonBlank() is { } key)
            {
                Guarded.Run(() => _account.RecoverAsync(key));
            }
        }
    }

    // Parts

    private void Header(string glyph, string title, string message)
    {
        Add(new Border
        {
            Style = (Style)Application.Current.Resources["GateTileStyle"], HorizontalAlignment = HorizontalAlignment.Center,
            Child = new FontIcon { Glyph = glyph, Style = (Style)Application.Current.Resources["GateGlyphStyle"] },
        });
        var heading = GateParts.Text(title, "SubtitleTextBlockStyle");
        heading.TextAlignment = TextAlignment.Center;
        AutomationProperties.SetHeadingLevel(heading, AutomationHeadingLevel.Level1);
        AutomationProperties.SetLiveSetting(heading, AutomationLiveSetting.Polite);
        Add(heading);
        var text = GateParts.Text(message);
        text.Margin = new Thickness(0, 0, 0, 12);
        Add(text);
    }

    private void Add(UIElement element) => _content.Children.Add(element);

    private void AddError() => Add(_error);

    private Button AddButton(string text, Action action, bool isPrimary = false, string? glyph = null)
    {
        var button = GateParts.Button(text, glyph, action, isPrimary);
        Add(button);
        _first ??= button;
        return button;
    }

    private void AddSignIn() => AddButton("Sign in with Copera", () => Guarded.Run(_account.SignInAsync), isPrimary: true, Glyphs.Globe);

    private void AddSignOut() => Add(GateParts.Link("Sign out", () => Guarded.Run(() => _account.SignOutAsync())));

    private static void OnEnter(TextBox field, Action submit) => field.KeyDown += (_, e) =>
    {
        if (e.Key == VirtualKey.Enter)
        {
            e.Handled = true;
            submit();
        }
    };
}
