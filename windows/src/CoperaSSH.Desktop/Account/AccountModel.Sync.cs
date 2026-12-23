using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

// What the vaults of the account are doing.
public sealed partial class AccountModel
{
    /// <summary>Something about the vaults of the account changed: read the status again.</summary>
    public event EventHandler? StatusChanged;

    /// <summary>What the vaults of the account report, on the UI thread.</summary>
    internal event EventHandler<SyncNotification>? Notified;

    /// <summary>The vaults of the account; <c>null</c> until it is unlocked.</summary>
    public SyncedVaultRepository? Repository => _repository;

    /// <summary><c>null</c> for a vault of this PC.</summary>
    public VaultSyncStatus? StatusOf(ObjectId vaultId) => _repository?.GetStatus(vaultId);

    /// <summary>One line for the sidebar.</summary>
    public string Describe(ObjectId vaultId) =>
        !IsReady ? "On this PC only" : StatusOf(vaultId) is { } status ? AccountText.Describe(status) ?? "Synced" : "Syncing…";

    /// <summary>"Sync now".</summary>
    public Task SyncAsync() => _repository is { } repository ? PerformAsync(repository.SyncNowAsync) : Task.CompletedTask;

    private void OnNotified(object? sender, SyncNotification notification) => _context.Post(
        _ =>
        {
            if (sender == _repository)
            {
                if (notification is SyncNotification.Pairing { Request: var request })
                {
                    FollowPairing(request);
                }

                if (notification is SyncNotification.StatusChanged && _move is not null)
                {
                    _ = MoveLocalItemsAsync(MovePass.Advance);
                }

                Notified?.Invoke(this, notification);
                StatusChanged?.Invoke(this, EventArgs.Empty);
            }
        },
        null);

    private void ForgetSharing()
    {
        CloseApproval();
        Devices = [];
        StatusChanged?.Invoke(this, EventArgs.Empty);
    }
}
