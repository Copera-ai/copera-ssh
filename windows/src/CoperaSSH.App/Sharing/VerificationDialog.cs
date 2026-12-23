using System.ComponentModel;
using CoperaSSH.App.Account;
using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.Sync;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Sharing;

/// <summary>Comparing security codes with another member, from either side.</summary>
internal sealed partial class VerificationDialog : ContentDialog
{
    private readonly SharingModel _model;
    private readonly VerificationFlow _flow;
    private Func<Task>? _primary;
    private Func<Task>? _secondary;
    private bool _isMismatch;
    private string? _startOverProblem;

    public VerificationDialog(SharingModel model, VerificationFlow flow)
    {
        (_model, _flow) = (model, flow);
        Title = $"Verify {flow.OtherName}";
        flow.PropertyChanged += OnChanged;
        model.PropertyChanged += OnChanged;
        PrimaryButtonClick += (_, e) => Answer(e, _primary);
        SecondaryButtonClick += (_, e) => Answer(e, _secondary);
        Closed += (_, _) =>
        {
            flow.PropertyChanged -= OnChanged;
            model.PropertyChanged -= OnChanged;
            if (model.Verification == flow)
            {
                Guarded.Run(model.CloseVerificationAsync);
            }
        };
        Refresh();
    }

    /// <summary>What happens next shows here.</summary>
    private void Answer(ContentDialogButtonClickEventArgs e, Func<Task>? action)
    {
        e.Cancel = true;
        if (action is not null)
        {
            IsPrimaryButtonEnabled = IsSecondaryButtonEnabled = false;
            Guarded.Run(async () =>
            {
                await action();
                Refresh(); // Also when nothing changed: the buttons work again.
            });
        }
    }

    private void OnChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (_model.Verification != _flow)
        {
            Hide(); // Signed out.
        }
        else if (sender == _flow)
        {
            Refresh();
        }
    }

    private void Refresh()
    {
        var (name, vault) = (_flow.OtherName, _flow.Verification.VaultName);
        var content = new StackPanel { Spacing = 16, Width = 400 };
        if (_isMismatch && _flow.State is VerificationState.Incoming or VerificationState.WaitingForOther)
        {
            content.Children.Add(new InfoBar
            {
                IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Warning, Title = "The codes did not match", Message = SharingText.Mismatch,
            });
        }

        (PrimaryButtonText, SecondaryButtonText, CloseButtonText, _primary, _secondary) = ("", "", "Close", null, null);
        switch (_flow.State)
        {
            case VerificationState.Incoming:
                Add($"{name} wants to compare security codes with you in {vault}.");
                Add($"After you accept, each of you sees a code of 6 digits. Compare them over a call or in person. The same code on both sides proves "
                    + "that nobody swapped your keys.");
                (PrimaryButtonText, SecondaryButtonText, CloseButtonText) = ("Accept", "Decline", "Later");
                (_primary, _secondary) = (_flow.AcceptAsync, _flow.DeclineAsync);
                break;
            case VerificationState.WaitingForOther:
                content.Children.Add(GateParts.Waiting(
                    _flow.IsInitiator && _flow.Verification.Status == ApiVerificationStatus.Pending ? $"Waiting for {name} to accept…" : $"Waiting for {name}…"));
                Add($"{name} needs to have {AppBrand.Name} open. You can also close this and come back later.");
                OfferCancel();
                break;
            case VerificationState.ShowCode { Code: var code }:
                content.Children.Add(GateParts.Code(code));
                Add($"Compare this code with {name} over a call or in person. Only continue if it matches exactly.");
                (PrimaryButtonText, SecondaryButtonText) = ("The codes match", "They don't match");
                (_primary, _secondary) = (_flow.ConfirmAsync, RejectAsync);
                break;
            case VerificationState.WaitingForOtherConfirm:
                content.Children.Add(GateParts.Waiting($"Waiting for {name} to confirm the code…"));
                OfferCancel();
                break;
            case VerificationState.Completed:
                Add($"{name} is verified in {vault}. If their security key ever changes, Sharing warns you.");
                CloseButtonText = "Done";
                break;
            case VerificationState.Ended { Status: var status }:
                Add(SharingText.EndOf(status));
                CloseButtonText = "Done";
                break;
            case VerificationState.Failed failure:
                Add($"The verification could not continue. {failure.Message}");
                if (_startOverProblem is not null)
                {
                    content.Children.Add(GateParts.Text(_startOverProblem, "ErrorTextStyle"));
                }

                PrimaryButtonText = "Start over";
                _primary = StartOverAsync;
                break;
        }

        Content = content;
        IsPrimaryButtonEnabled = IsSecondaryButtonEnabled = true;

        void Add(string text) => content.Children.Add(GateParts.Text(text, "BodyTextBlockStyle"));

        void OfferCancel()
        {
            if (_flow.IsInitiator)
            {
                (SecondaryButtonText, _secondary) = ("Cancel verification", _flow.CancelAsync);
            }
        }
    }

    /// <summary>The new one opens in its own dialog, and this one closes.</summary>
    private async Task StartOverAsync()
    {
        await _model.StartOverAsync(_flow);
        _startOverProblem = _model.Error;
    }

    private Task RejectAsync()
    {
        _isMismatch = true;
        return _flow.RejectCodeAsync();
    }
}
