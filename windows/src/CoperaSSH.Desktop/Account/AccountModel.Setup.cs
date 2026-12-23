using System.ComponentModel;
using CoperaSSH.Core;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

// The keys of this PC: the recovery key of a new account, and joining one that has keys.
public sealed partial class AccountModel
{
    private RecoveryKeyConfirmation? _recovery;
    private PairingRequestFlow? _pairing;
    private bool _isConfirming;
    private bool _usesRecoveryKey;

    /// <summary>The key to show once, and the groups to type again.</summary>
    public RecoveryKeyConfirmation? Recovery
    {
        get => _recovery;
        private set => Set(ref _recovery, value, nameof(Recovery));
    }

    /// <summary><c>null</c> until the user asks for an approval.</summary>
    public PairingState? Pairing => _pairing?.State;

    public Task CreateRecoveryKeyAsync() => PerformAsync(async () =>
    {
        _isConfirming = false;
        Recovery = await Session!.BeginSetupAsync();
    });

    /// <summary>"Continue" once the key is saved, and "Show the key again".</summary>
    public void ConfirmRecoveryKey(bool isConfirming)
    {
        Error = null;
        _isConfirming = isConfirming;
        Refresh();
    }

    /// <param name="typed">By the index of the group, from 0.</param>
    public Task FinishSetupAsync(IReadOnlyDictionary<int, string> typed) => PerformAsync(() => Session!.CompleteSetupAsync(typed));

    /// <summary>"Use recovery key", and back to asking another device.</summary>
    public async Task UseRecoveryKeyAsync(bool uses)
    {
        Error = null;
        _usesRecoveryKey = uses;
        Refresh();
        if (uses)
        {
            await CancelPairingAsync();
        }
    }

    public Task RecoverAsync(string recoveryKey) => PerformAsync(() => Session!.RecoverAsync(recoveryKey.Trim()));

    /// <summary>Asks the other devices of the account to approve this PC.</summary>
    public void StartPairing()
    {
        StopPairing();
        Error = null;
        _pairing = Session!.CreatePairingRequest();
        _pairing.PropertyChanged += OnPairingChanged;
        _ = _pairing.StartAsync();
        RaisePropertyChanged(nameof(Pairing));
    }

    /// <summary>"Cancel", or "The numbers don't match".</summary>
    public async Task CancelPairingAsync()
    {
        var pairing = _pairing;
        StopPairing(dispose: false);
        if (pairing is not null)
        {
            await pairing.CancelAsync();
            pairing.Dispose();
        }
    }

    private void StopPairing(bool dispose = true)
    {
        if (_pairing is null)
        {
            return;
        }

        _pairing.PropertyChanged -= OnPairingChanged;
        if (dispose)
        {
            _pairing.Dispose();
        }

        _pairing = null;
        RaisePropertyChanged(nameof(Pairing));
    }

    private void OnPairingChanged(object? sender, PropertyChangedEventArgs change) => RaisePropertyChanged(nameof(Pairing));

    public void CopyRecoveryKey(string recoveryKey)
    {
        _shell.CopySecret(recoveryKey);
        Notice = "Recovery key copied.";
    }

    /// <summary>Into a text file the user picks.</summary>
    public async Task SaveRecoveryKeyAsync(string recoveryKey)
    {
        if (await _shell.PickSaveFileAsync($"{AppBrand.Name} recovery key", "Text file", ".txt") is not { } path)
        {
            return;
        }

        var text = $"""
            {AppBrand.Name} recovery key

            {recoveryKey}

            Keep this file somewhere safe and offline. Anyone who can sign in to your account and has this key can open your vaults.
            Created {DateTime.Now:d}.
            """;
        try
        {
            await File.WriteAllTextAsync(path, text.ReplaceLineEndings());
            Notice = "Recovery key saved.";
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            Error = "The file could not be saved. Choose another place.";
        }
    }

    /// <summary>"New recovery key": the previous one stops working.</summary>
    public async Task ChangeRecoveryKeyAsync()
    {
        var request = new ConfirmRequest(
            "Make a new recovery key?", "The recovery key you saved before stops working. You see the new one once.", "Make a new key");
        if (await _dialogs.AskAsync(request) != DialogChoice.Primary)
        {
            return;
        }

        RecoveryKeyChange? change = null;
        await PerformAsync(async () => change = await Session!.RotateRecoveryKeyAsync());
        if (change is not null)
        {
            await _dialogs.ShowRecoveryKeyAsync(this, change);
        }
    }

    private void ForgetRecoveryKey()
    {
        _isConfirming = false;
        Recovery = null;
    }
}
