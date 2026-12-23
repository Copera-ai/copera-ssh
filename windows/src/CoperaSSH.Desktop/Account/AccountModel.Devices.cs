using CoperaSSH.Api;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

// The devices of the account: the list, and approving a new one from here.
public sealed partial class AccountModel
{
    private IReadOnlyList<ApiDevice> _devices = [];
    private PairingApprovalFlow? _approval;

    public IReadOnlyList<ApiDevice> Devices
    {
        get => _devices;
        private set => SetProperty(ref _devices, value);
    }

    /// <summary>
    /// A device that asks to join. Its <see cref="PairingFlow.State"/> says nothing until <see cref="StartApproval"/>.
    /// </summary>
    public PairingApprovalFlow? Approval
    {
        get => _approval;
        private set => SetProperty(ref _approval, value);
    }

    /// <summary>The user agreed to look at the numbers of <see cref="Approval"/>.</summary>
    public bool IsApproving { get; private set; }

    /// <summary>Only reads, so it does not wait for an operation that runs: the list is wanted as soon as the account opens.</summary>
    public async Task LoadDevicesAsync()
    {
        if (!IsReady || Session is not { } session || User is not { } user)
        {
            return;
        }

        try
        {
            var devices = await session.GetDevicesAsync();
            if (IsReady && User?.DeviceId == user.DeviceId)
            {
                Devices = devices;
            }
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            if (IsReady && Devices.Count == 0)
            {
                Error = AccountText.Describe(exception);
            }
        }
    }

    /// <summary>Asks first. Removing this PC signs it out.</summary>
    public async Task RemoveDeviceAsync(ApiDevice device)
    {
        ArgumentNullException.ThrowIfNull(device);
        if (device.Id == User?.DeviceId)
        {
            await SignOutAsync();
            return;
        }

        var request = new ConfirmRequest(
            $"Remove “{device.Name}”?",
            "This device can no longer sign in. If it may have been compromised, anything it could read should be treated as exposed.",
            "Remove")
        { IsDestructive = true };
        if (await _dialogs.AskAsync(request) == DialogChoice.Primary)
        {
            await PerformAsync(async () =>
            {
                await Session!.RevokeDeviceAsync(device.Id);
                Devices = await Session.GetDevicesAsync();
                Notice = $"{device.Name} was removed.";
            });
        }
    }

    /// <summary>"Approve a new device": looks for one that waits.</summary>
    public Task CheckPairingRequestsAsync() => PerformAsync(async () =>
    {
        if ((await Session!.GetPairingRequestsAsync()) is [var request, ..])
        {
            OfferApproval(request);
        }
        else
        {
            Notice = "No device is waiting for approval. Start on the new device first.";
        }
    });

    public void StartApproval()
    {
        if (Approval is { } approval && !IsApproving)
        {
            IsApproving = true;
            _ = approval.StartAsync();
            RaisePropertyChanged(nameof(IsApproving));
        }
    }

    /// <summary>The question is over, whatever the answer was.</summary>
    public void CloseApproval()
    {
        var hasNewDevice = Approval?.State is PairingState.Approved;
        Approval?.Dispose();
        IsApproving = false;
        Approval = null;
        if (hasNewDevice)
        {
            _ = LoadDevicesAsync(); // It never throws.
        }
    }

    /// <summary>One at a time: another device asks again, or is found by <see cref="CheckPairingRequestsAsync"/>.</summary>
    private void OfferApproval(ApiPairingRequest request)
    {
        if (Approval is null && IsReady)
        {
            Approval = Session!.CreatePairingApproval(request);
        }
    }

    private void FollowPairing(ApiPairingRequest request)
    {
        if (request.DeviceId == User?.DeviceId)
        {
            return;
        }

        if (request.Status == ApiPairingStatus.Pending)
        {
            OfferApproval(request);
        }
        else if (Approval?.Request.Id == request.Id && !IsApproving)
        {
            CloseApproval(); // Answered on another device, or taken back.
        }
    }
}
