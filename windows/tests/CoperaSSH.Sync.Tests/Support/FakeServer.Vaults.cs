using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

// Vaults, rotation and owner transfer (docs/api-sharing.md).
internal sealed partial class FakeServer
{
    private readonly Dictionary<(ObjectId Vault, ObjectId User), ApiVaultGrant?> _withheld = [];

    /// <summary>What a rotation of these vaults fails with.</summary>
    internal Dictionary<ObjectId, ApiException> RotationFailures { get; } = [];

    /// <summary>In the order they were created.</summary>
    internal List<FakeVault> Vaults { get; } = [];

    internal FakeVault VaultOf(ObjectId id) => Vaults.Single(vault => vault.Id == id);

    /// <summary>Goes on showing a member the grant they have now, as if a rotation had not reached them.</summary>
    internal void WithholdGrant(ObjectId vaultId, ObjectId userId) => _withheld[(vaultId, userId)] = VaultOf(vaultId).Member(userId)!.Grant;

    internal void ReleaseGrant(ObjectId vaultId, ObjectId userId) => _withheld.Remove((vaultId, userId));

    internal IReadOnlyList<ApiVault> GetVaults(Caller caller) =>
        [.. Vaults.Where(vault => vault.Member(caller.UserId) is not null).Select(vault => View(vault, caller.UserId))];

    internal ApiVault GetVault(Caller caller, ObjectId id) => View(Known(id, caller), caller.UserId);

    internal ApiVault CreateVault(Caller caller, ApiCreateVaultRequest request, string proof)
    {
        RequireProof(caller, proof);
        if (request.Grant.UserId != caller.UserId || request.Grant.GranterId != caller.UserId || request.Grant.KeyVersion != 1)
        {
            throw Fail(400, ApiErrorCode.InvalidGrant);
        }

        if (Vaults.Any(vault => vault.Id == request.Id))
        {
            throw Fail(409, ApiErrorCode.VaultExists);
        }

        if (request.Kind == ApiVaultKind.Personal && Vaults.Any(vault => vault.Kind == ApiVaultKind.Personal && vault.OwnerId == caller.UserId))
        {
            throw Fail(409, ApiErrorCode.PersonalVaultExists);
        }

        var vault = new FakeVault(request.Id, request.Kind) { Name = request.Name, OwnerId = caller.UserId };
        vault.Members.Add(new FakeMember(caller.UserId, ApiRole.Owner) { State = ApiMemberState.Active, Grant = request.Grant, WasGranted = true });
        Vaults.Add(vault);
        EmitMembership(vault, ApiMembershipReason.Created);
        return View(vault, caller.UserId);
    }

    internal ApiVault RenameVault(Caller caller, ObjectId id, string name)
    {
        var vault = Managed(id, caller);
        vault.Name = name.Length is > 0 and <= 100 ? name : throw Fail(400, ApiErrorCode.ValidationError);
        EmitMembership(vault, ApiMembershipReason.Updated);
        return View(vault, caller.UserId);
    }

    internal void DeleteVault(Caller caller, ObjectId id, string proof)
    {
        var vault = Owned(id, caller);
        RequireProof(caller, proof);
        Drop(vault);
    }

    internal ApiVault TransferOwnership(Caller caller, ObjectId id, ObjectId userId, string proof)
    {
        var vault = Owned(id, caller);
        RequireProof(caller, proof);
        var target = vault.Member(userId) ?? throw Fail(400, ApiErrorCode.NotFound);
        if (userId == caller.UserId || target.State != ApiMemberState.Active)
        {
            throw Fail(409, ApiErrorCode.MemberState);
        }

        vault.Access.RemoveAll(entry => entry.PrincipalType == ApiPrincipalType.User && entry.PrincipalId == userId);
        vault.Access.Add(new FakeAccess(ApiPrincipalType.User, caller.UserId, ApiRole.Manager, userId));
        vault.OwnerId = userId;
        Reconcile(vault);
        EmitMembership(vault, ApiMembershipReason.OwnerChanged, userId);
        return View(vault, caller.UserId);
    }

    /// <summary>All or nothing, in the order of the "Rotation" checks.</summary>
    internal ApiRotateVaultResponse RotateVault(Caller caller, ObjectId id, ApiRotateVaultRequest request, string proof)
    {
        var vault = Managed(id, caller);
        RequireProof(caller, proof);
        if (RotationFailures.TryGetValue(id, out var failure))
        {
            throw failure;
        }

        CheckKeyVersion(vault, request.FromKeyVersion);
        var grantees = request.Grants.Select(grant => grant.UserId).ToHashSet();
        if (request.KeyVersion != request.FromKeyVersion + 1 || grantees.Count != request.Grants.Count
            || request.Grants.Any(grant => grant.KeyVersion != request.KeyVersion || grant.GranterId != caller.UserId))
        {
            throw Fail(400, ApiErrorCode.InvalidGrant);
        }

        var parked = request.PendingUserIds.ToHashSet();
        if (parked.Count != request.PendingUserIds.Count || parked.Overlaps(grantees) || parked.Contains(caller.UserId) || parked.Contains(vault.OwnerId))
        {
            throw Fail(400, ApiErrorCode.ValidationError);
        }

        if (vault.OwnerId != caller.UserId && parked.Any(userId => vault.Member(userId)?.Role == ApiRole.Manager))
        {
            throw Fail(403, ApiErrorCode.OwnerOnly);
        }

        if (!vault.ActiveIds.SetEquals(grantees.Union(parked)))
        {
            throw Fail(409, ApiErrorCode.RotationMismatch);
        }

        var live = vault.Items.Values.Where(item => !item.Deleted).Select(item => item.Id).ToHashSet();
        if (request.Items.Count != live.Count || !live.SetEquals(request.Items.Select(item => item.Id)))
        {
            throw Fail(409, ApiErrorCode.RotationMismatch);
        }

        CheckRevs(vault, request.Items.Select(item => (item.Id, item.BaseRev)));

        vault.ChangeSeq++;
        foreach (var item in request.Items)
        {
            CheckBlob(item.Blob);
            var current = vault.Items[item.Id];
            vault.Items[item.Id] = current with { Rev = current.Rev + 1, Seq = vault.ChangeSeq, KeyVersion = request.KeyVersion, Blob = item.Blob };
        }

        foreach (var member in vault.Members.Where(member => member.State == ApiMemberState.Active))
        {
            member.Grant = request.Grants.FirstOrDefault(grant => grant.UserId == member.UserId);
            member.State = member.Grant is null ? ApiMemberState.Pending : ApiMemberState.Active;
        }

        (vault.KeyVersion, vault.RotationPending) = (request.KeyVersion, false);
        EmitMembership(vault, ApiMembershipReason.Rotated);
        EmitChange(vault);
        return new ApiRotateVaultResponse(vault.KeyVersion, vault.ChangeSeq);
    }

    /// <summary>A member in any state.</summary>
    private FakeVault Known(ObjectId id, Caller caller) =>
        Vaults.FirstOrDefault(vault => vault.Id == id && vault.Member(caller.UserId) is not null) ?? throw Fail(400, ApiErrorCode.NotFound);

    private FakeVault Active(ObjectId id, Caller caller) =>
        Known(id, caller) is var vault && vault.Member(caller.UserId)!.State == ApiMemberState.Active
            ? vault
            : throw Fail(403, ApiErrorCode.PendingMember);

    private FakeVault Managed(ObjectId id, Caller caller) =>
        Active(id, caller) is var vault && vault.Member(caller.UserId)!.Role.IsManagerOrAbove() ? vault : throw Fail(403, ApiErrorCode.ManagerOnly);

    private FakeVault Owned(ObjectId id, Caller caller) =>
        Known(id, caller) is var vault && vault.OwnerId == caller.UserId ? vault : throw Fail(403, ApiErrorCode.OwnerOnly);

    private void Drop(FakeVault vault)
    {
        Vaults.Remove(vault);
        foreach (var verification in Verifications.Values.Where(verification => verification.VaultId == vault.Id).ToList())
        {
            Verifications.Remove(verification.Id);
        }

        EmitMembership(vault, ApiMembershipReason.Deleted);
    }

    private ApiVault View(FakeVault vault, ObjectId viewer) => new(
        vault.Id, vault.Name, vault.Kind, vault.OwnerId, vault.KeyVersion, vault.ChangeSeq, vault.RotationPending, vault.Members.Count,
        vault.Members.Count(member => member.State == ApiMemberState.Pending), Date, Date, View(vault.Member(viewer)!, vault, viewer));

    private ApiMember View(FakeMember member, FakeVault vault, ObjectId viewer)
    {
        var user = Users[member.UserId];
        var isMe = member.UserId == viewer;
        return new ApiMember(
            user.Id, user.Name, user.Email, member.Role, member.State, SourcesOf(member.UserId, vault), Date, user.Bundle?.IdentityPublicKey,
            member.State == ApiMemberState.Active ? Date : null, isMe ? _withheld.GetValueOrDefault((vault.Id, viewer), member.Grant) : null,
            isMe ? null : vault.Pins.GetValueOrDefault((viewer, member.UserId)));
    }

    private void EmitChange(FakeVault vault) => Send(new SyncEvent.VaultChanged(vault.Id, vault.ChangeSeq), vault.ActiveIds);

    private void EmitMembership(FakeVault vault, ApiMembershipReason reason, ObjectId? userId = null) => Send(
        new SyncEvent.MembershipChanged(vault.Id, reason, userId),
        vault.Members.Select(member => member.UserId).Concat(userId is { } id ? [id] : []));

    private void EmitToManagers(FakeVault vault, ApiMembershipReason reason, ObjectId? userId = null) => Send(
        new SyncEvent.MembershipChanged(vault.Id, reason, userId),
        vault.Members.Where(member => member.Role.IsManagerOrAbove()).Select(member => member.UserId));

    internal sealed class FakeVault(ObjectId id, ApiVaultKind kind)
    {
        internal ObjectId Id { get; } = id;

        internal ApiVaultKind Kind { get; } = kind;

        internal string Name { get; set; } = "";

        internal ObjectId OwnerId { get; set; }

        internal long KeyVersion { get; set; } = 1;

        internal long ChangeSeq { get; set; }

        internal bool RotationPending { get; set; }

        internal List<FakeAccess> Access { get; } = [];

        /// <summary>In the order they joined.</summary>
        internal List<FakeMember> Members { get; } = [];

        internal Dictionary<string, ApiItemEnvelope> Items { get; } = [];

        internal Dictionary<(ObjectId Pinner, ObjectId Subject), ApiPin> Pins { get; } = [];

        internal HashSet<ObjectId> ActiveIds =>
            [.. Members.Where(member => member.State == ApiMemberState.Active).Select(member => member.UserId)];

        internal FakeMember? Member(ObjectId userId) => Members.Find(member => member.UserId == userId);
    }

    internal sealed class FakeMember(ObjectId userId, ApiRole role)
    {
        internal ObjectId UserId { get; } = userId;

        internal ApiRole Role { get; set; } = role;

        internal ApiMemberState State { get; set; } = ApiMemberState.Pending;

        internal ApiVaultGrant? Grant { get; set; }

        /// <summary>Losing this member means a rotation.</summary>
        internal bool WasGranted { get; set; }
    }

    internal sealed record FakeAccess(ApiPrincipalType PrincipalType, ObjectId PrincipalId, ApiRole Role, ObjectId AddedBy);
}
