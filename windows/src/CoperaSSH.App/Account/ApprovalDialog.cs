using System.ComponentModel;
using CoperaSSH.Desktop;
using CoperaSSH.Sync;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Account;

/// <summary>Another device asks to join the account: the question, the numbers to compare, and how it ended.</summary>
internal sealed partial class ApprovalDialog : ContentDialog
{
    private readonly AccountModel _account;
    private readonly PairingApprovalFlow _approval;

    public ApprovalDialog(AccountModel account, PairingApprovalFlow approval)
    {
        (_account, _approval) = (account, approval);
        approval.PropertyChanged += OnChanged;
        account.PropertyChanged += OnChanged;
        PrimaryButtonClick += (_, e) =>
        {
            e.Cancel = true; // The answer shows here.
            if (!account.IsApproving)
            {
                account.StartApproval();
            }
            else
            {
                IsPrimaryButtonEnabled = false;
                Guarded.Run(approval.ApproveAsync);
            }
        };
        Closed += (_, _) =>
        {
            approval.PropertyChanged -= OnChanged;
            account.PropertyChanged -= OnChanged;
            Guarded.Run(CloseAsync);
        };
        Refresh();
    }

    /// <summary>Closing without an answer is a no.</summary>
    private async Task CloseAsync()
    {
        if (_account.Approval != _approval)
        {
            return;
        }

        await _approval.DenyAsync();
        _account.CloseApproval();
    }

    private void OnChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (_account.Approval != _approval)
        {
            Hide(); // Answered on another device.
        }
        else if (sender == _approval || change.PropertyName == nameof(AccountModel.IsApproving))
        {
            Refresh();
        }
    }

    private void Refresh()
    {
        var device = _approval.Request.DeviceName;
        (Title, Content, PrimaryButtonText, CloseButtonText) = _approval.State switch
        {
            PairingState.Confirm confirm => (
                "Do the numbers match?",
                new StackPanel
                {
                    Spacing = 16,
                    Children =
                    {
                        GateParts.Text($"Allow “{device}” only if it shows the same numbers. It will be able to open all your vaults.", "BodyTextBlockStyle"),
                        GateParts.Code(confirm.Code),
                    },
                },
                "The numbers match", "They don't match"),
            PairingState.Approved => ("Device approved", Text($"“{device}” can now open your vaults."), "", "Done"),
            PairingState.Denied => ("Device not approved", Text("Nothing was shared with that device."), "", "Done"),
            PairingState.Failed failure => ("Approval failed", Text(failure.Message), "", "Done"),
            _ when _account.IsApproving => (
                "Connecting to the new device", (object)GateParts.Waiting("Waiting for the other device to show its numbers…"), "", "Cancel"),
            _ => (
                "Approve a new device?", Text($"“{device}” wants to join your account. Only approve it if you just signed in there."), "Approve", "Deny"),
        };
        IsPrimaryButtonEnabled = true;

        static object Text(string text) => GateParts.Text(text, "BodyTextBlockStyle");
    }
}
