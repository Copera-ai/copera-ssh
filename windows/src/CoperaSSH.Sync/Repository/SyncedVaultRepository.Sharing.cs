using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

// Shared vaults (docs/api-sharing.md). Each change runs a round at the end: it rotates and grants what the change needs.
public sealed partial class SyncedVaultRepository
{
    public Task<Vault> CreateSharedVaultAsync(string name) => ExclusiveAsync(async cancellationToken =>
    {
        var info = await CreateVaultAsync(name, ApiVaultKind.Shared, cancellationToken);
        await RunFullPassAsync(cancellationToken);
        return info.ToModel();
    });

    /// <summary>Owner or manager.</summary>
    public Task RenameVaultAsync(ObjectId vaultId, string name) =>
        ChangeAsync(vaultId, cancellationToken => _api.RenameVaultAsync(vaultId, name, cancellationToken));

    /// <summary>Owner only: with its items, for everyone. Changes of this user that were not sent stay to be copied.</summary>
    public Task DeleteVaultAsync(ObjectId vaultId) => ExclusiveAsync(async cancellationToken =>
    {
        var vault = RequireOwner(vaultId);
        await _api.DeleteVaultAsync(vaultId, _context.Proof, cancellationToken);
        MarkRemoved(vault);
    });

    /// <summary>Owner only, to an active member. This user stays as a manager.</summary>
    public Task TransferOwnershipAsync(ObjectId vaultId, ObjectId userId) => ExclusiveAsync(async cancellationToken =>
    {
        RequireOwner(vaultId);
        await _api.TransferOwnershipAsync(vaultId, userId, _context.Proof, cancellationToken);
        await RunFullPassAsync(cancellationToken);
    });

    /// <summary>Owner first, each with what this user knows about their key.</summary>
    public async Task<IReadOnlyList<VaultMember>> GetMembersAsync(ObjectId vaultId, CancellationToken cancellationToken = default)
    {
        var members = await _api.GetMembersAsync(vaultId, cancellationToken);
        return await RunWithKeys(() => members.Select(member => DescribeMember(member, vaultId)).ToList());
    }

    public Task<IReadOnlyList<ApiAccessEntry>> GetAccessAsync(ObjectId vaultId, CancellationToken cancellationToken = default) =>
        _api.GetAccessAsync(vaultId, cancellationToken);

    /// <summary>Adds a person or a team. Members who have keys get the vault key right away.</summary>
    public Task AddAccessAsync(ObjectId vaultId, ApiPrincipalType principalType, ObjectId principalId, ApiRole role) =>
        ChangeAsync(vaultId, cancellationToken => _api.PutAccessAsync(
            vaultId, new ApiPutAccessRequest(principalType, principalId, role), _context.Proof, cancellationToken));

    public Task ChangeAccessAsync(ObjectId vaultId, ApiPrincipalType principalType, ObjectId principalId, ApiRole role) =>
        ChangeAsync(vaultId, cancellationToken => _api.UpdateAccessAsync(
            vaultId, principalType, principalId, role, _context.Proof, cancellationToken));

    /// <summary>
    /// The keys rotate when someone lost access. Say: "[name] will lose access to new changes. They may have kept copies of
    /// passwords and keys they could already see, so rotate those credentials on your servers."
    /// </summary>
    public Task RemoveAccessAsync(ObjectId vaultId, ApiPrincipalType principalType, ObjectId principalId) =>
        ChangeAsync(vaultId, cancellationToken => _api.DeleteAccessAsync(vaultId, principalType, principalId, cancellationToken));

    /// <summary>
    /// Leaves a shared vault, or declines one that waits for access. A member through a team and the owner cannot:
    /// <see cref="ApiErrorCode.TeamMember"/>, <see cref="ApiErrorCode.OwnerCannotLeave"/>.
    /// </summary>
    public Task LeaveAsync(ObjectId vaultId) => ExclusiveAsync(async cancellationToken =>
    {
        VaultRuntime vault;
        lock (_state)
        {
            vault = Find(vaultId);
        }

        await _api.LeaveVaultAsync(vaultId, cancellationToken);
        MarkRemoved(vault);
    });

    public Task<ApiPage<ApiDirectoryMember>> FindPeopleAsync(
        string? query, string? cursor = null, CancellationToken cancellationToken = default) =>
        _api.GetDirectoryMembersAsync(query, cursor, cancellationToken: cancellationToken);

    public Task<ApiPage<ApiDirectoryTeam>> FindTeamsAsync(
        string? query, string? cursor = null, CancellationToken cancellationToken = default) =>
        _api.GetDirectoryTeamsAsync(query, cursor, cancellationToken: cancellationToken);

    public Task<ApiVerifications> GetVerificationsAsync(CancellationToken cancellationToken = default) =>
        _api.GetVerificationsAsync(cancellationToken);

    /// <exception cref="SyncException"><see cref="SyncError.MalformedServerData"/> when it is not the one that was asked for.</exception>
    public async Task<ApiVerification> StartVerificationAsync(
        ObjectId vaultId, ObjectId userId, CancellationToken cancellationToken = default)
    {
        var verification = await _api.CreateVerificationAsync(vaultId, userId, cancellationToken);
        return (verification.VaultId, verification.InitiatorId, verification.ResponderId) == (vaultId, UserId, userId)
            ? verification
            : throw new SyncException(SyncError.MalformedServerData, "verification");
    }

    /// <summary>Drives a verification from either side. Call it on the UI thread.</summary>
    public VerificationFlow CreateVerificationFlow(ApiVerification verification) => new(this, verification);

    internal ObjectId UserId => _context.UserId;

    /// <summary>For work outside a round: the keys cannot go away while it runs.</summary>
    /// <exception cref="SyncException"><see cref="SyncError.Locked"/> after signing out.</exception>
    internal Task<T> RunWithKeys<T>(Func<T> work) => Run(() => _stopped ? throw new SyncException(SyncError.Locked) : work());

    internal Task<T> RunWithKeys<T>(Func<AccountContext, T> work) => RunWithKeys(() => work(_context));

    private Task<bool> ChangeAsync(ObjectId vaultId, Func<CancellationToken, Task> change) => ExclusiveAsync(async cancellationToken =>
    {
        RequireManager(vaultId);
        await change(cancellationToken);
        await RunFullPassAsync(cancellationToken);
    });

    private Task RunFullPassAsync(CancellationToken cancellationToken)
    {
        lock (_state)
        {
            _wantsRefresh = true;
        }

        return RunPassesAsync(cancellationToken);
    }

    private VaultRuntime RequireManager(ObjectId vaultId)
    {
        lock (_state)
        {
            return Find(vaultId) is { CanManage: true } vault ? vault : throw new SyncException(SyncError.NotManager);
        }
    }

    private VaultRuntime RequireOwner(ObjectId vaultId) =>
        RequireManager(vaultId) is { IsOwner: true } vault ? vault : throw new SyncException(SyncError.NotManager);
}
