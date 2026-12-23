using CoperaSSH.Api;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

// Comparing security codes with another member (docs/E2E-vaults.md §7).
public sealed partial class SharingModel
{
    private IReadOnlyList<ApiVerification> _requests = [];
    private VerificationFlow? _verification;
    private SyncedVaultRepository? _requestsOf;

    /// <summary>Others who wait for this user to compare codes.</summary>
    public IReadOnlyList<ApiVerification> Requests
    {
        get => _requests;
        private set => SetProperty(ref _requests, value);
    }

    /// <summary>The one on screen.</summary>
    public VerificationFlow? Verification
    {
        get => _verification;
        private set => SetProperty(ref _verification, value);
    }

    /// <summary>Starts one with a member, or goes on with the one that is open between the two.</summary>
    public Task VerifyAsync(VaultMember member)
    {
        ArgumentNullException.ThrowIfNull(member);
        return VerifyAsync(Vault.Id, member.Member.UserId);
    }

    /// <summary>
    /// "Start over", for one that could not continue: a new one with the same person, whatever vault is on screen by now. When
    /// it cannot begin, the old one stays on screen and <see cref="Error"/> says why.
    /// </summary>
    public Task StartOverAsync(VerificationFlow failed)
    {
        ArgumentNullException.ThrowIfNull(failed);
        var over = failed.Verification;
        return VerifyAsync(over.VaultId, failed.IsInitiator ? over.ResponderId : over.InitiatorId);
    }

    private Task VerifyAsync(ObjectId vaultId, ObjectId userId) => RunAsync(async repository =>
        {
            ApiVerification verification;
            try
            {
                verification = await repository.StartVerificationAsync(vaultId, userId);
            }
            catch (ApiException exception) when (exception.Code == ApiErrorCode.VerificationOpen)
            {
                var all = await repository.GetVerificationsAsync();
                verification = all.Incoming.Concat(all.Outgoing).First(open => open.Id == exception.VerificationId);
            }

            Open(verification);
        });

    public void Open(ApiVerification verification)
    {
        if (Repository is { } repository)
        {
            Verification?.Dispose();
            Verification = repository.CreateVerificationFlow(verification);
            Verification.Start();
        }
    }

    /// <summary>Off the screen. One that is not over can be opened again.</summary>
    public async Task CloseVerificationAsync()
    {
        Verification?.Dispose();
        Verification = null;
        try
        {
            await ReadVerificationsAsync();
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            // Offline: the next event brings them.
        }

        Reload();
    }

    internal async Task ReadVerificationsAsync()
    {
        if (Repository is not { } repository)
        {
            Requests = [];
            return;
        }

        _requestsOf = repository;
        var all = await repository.GetVerificationsAsync();
        if (repository == Repository)
        {
            Requests = [.. all.Incoming.Where(request => request.Status is ApiVerificationStatus.Pending or ApiVerificationStatus.Accepted
                or ApiVerificationStatus.Responded or ApiVerificationStatus.Revealed)];
        }
    }
}
