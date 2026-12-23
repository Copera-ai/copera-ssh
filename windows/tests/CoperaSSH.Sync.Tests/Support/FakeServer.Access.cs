using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

// People and teams with access, members, grants, pins, and the directory (docs/api-sharing.md; docs/E2E-vaults.md §6, §7, §9).
internal sealed partial class FakeServer
{
    private const int DirectoryPageSize = 2;

    private readonly List<FakeTeam> _teams = [];
    private readonly HashSet<ObjectId> _left = [];

    internal ObjectId CreateTeam(string name, params IEnumerable<ObjectId> participants)
    {
        _teams.Add(new FakeTeam(NewId(), name, [.. participants]));
        return _teams[^1].Id;
    }

    internal void AddParticipant(ObjectId teamId, ObjectId userId)
    {
        TeamOf(teamId).Participants.Add(userId);
        ReconcileAll();
    }

    internal void RemoveParticipant(ObjectId teamId, ObjectId userId)
    {
        TeamOf(teamId).Participants.Remove(userId);
        ReconcileAll();
    }

    /// <summary>The member left the Copera workspace, or was removed from it.</summary>
    internal void RemoveFromWorkspace(ObjectId userId)
    {
        _left.Add(userId);
        ReconcileAll();
    }

    /// <summary>A user with new keys, or a server that lies about them.</summary>
    internal void ReplaceIdentityKey(ObjectId userId, string publicKey) =>
        Users[userId].Bundle = Users[userId].Bundle! with { IdentityPublicKey = publicKey };

    internal IReadOnlyList<ApiAccessEntry> GetAccess(Caller caller, ObjectId vaultId) => [.. Active(vaultId, caller).Access.Select(View)];

    internal ApiAccessEntry PutAccess(Caller caller, ObjectId vaultId, ApiPutAccessRequest request, string proof)
    {
        var vault = Managed(vaultId, caller);
        RequireProof(caller, proof);
        return SetAccess(caller, vault, new FakeAccess(request.PrincipalType, request.PrincipalId, request.Role, caller.UserId));
    }

    internal ApiAccessEntry UpdateAccess(Caller caller, ObjectId vaultId, ApiPrincipalType type, ObjectId principalId, ApiRole role, string proof)
    {
        var vault = Managed(vaultId, caller);
        RequireProof(caller, proof);
        return SetAccess(caller, vault, EntryOf(vault, type, principalId) with { Role = role });
    }

    internal void DeleteAccess(Caller caller, ObjectId vaultId, ApiPrincipalType type, ObjectId principalId)
    {
        var vault = Managed(vaultId, caller);
        var entry = EntryOf(vault, type, principalId);
        if (entry.Role == ApiRole.Manager && vault.OwnerId != caller.UserId)
        {
            throw Fail(403, ApiErrorCode.OwnerOnly);
        }

        vault.Access.Remove(entry);
        Reconcile(vault);
        EmitToManagers(vault, ApiMembershipReason.AccessChanged);
    }

    /// <summary>Owner first. A pending member sees only themselves.</summary>
    internal IReadOnlyList<ApiMember> GetMembers(Caller caller, ObjectId vaultId)
    {
        var vault = Known(vaultId, caller);
        var seesAll = vault.Member(caller.UserId)!.State == ApiMemberState.Active;
        return
        [
            .. vault.Members.Where(member => seesAll || member.UserId == caller.UserId)
                .OrderBy(member => member.UserId != vault.OwnerId).ThenBy(member => Users[member.UserId].Name, StringComparer.Ordinal)
                .Select(member => View(member, vault, caller.UserId)),
        ];
    }

    internal ApiMember GrantMember(Caller caller, ObjectId vaultId, ObjectId userId, ApiVaultGrant grant, string proof)
    {
        var vault = Managed(vaultId, caller);
        RequireProof(caller, proof);
        var member = vault.Member(userId) ?? throw Fail(400, ApiErrorCode.NotFound);
        if (member.State != ApiMemberState.Pending)
        {
            throw Fail(409, ApiErrorCode.MemberState);
        }

        if (Users[userId].Bundle is null)
        {
            throw Fail(409, ApiErrorCode.KeysNotSetUp);
        }

        if (vault.RotationPending)
        {
            throw Fail(409, ApiErrorCode.RotationPending);
        }

        if (grant.UserId != userId || grant.GranterId != caller.UserId)
        {
            throw Fail(400, ApiErrorCode.InvalidGrant);
        }

        CheckKeyVersion(vault, grant.KeyVersion);
        (member.State, member.Grant, member.WasGranted) = (ApiMemberState.Active, grant, true);
        EmitMembership(vault, ApiMembershipReason.MemberGranted, userId);
        return View(member, vault, caller.UserId);
    }

    internal ApiPin PutPin(Caller caller, ObjectId vaultId, ObjectId subjectId, ApiPinKind kind, string pin, string proof)
    {
        var vault = Known(vaultId, caller);
        RequireProof(caller, proof);
        if (vault.Member(subjectId) is null)
        {
            throw Fail(400, ApiErrorCode.NotFound);
        }

        if (subjectId == caller.UserId || kind == ApiPinKind.Unknown || Bytes(pin, Pin.SealedSize)[0] != 1)
        {
            throw Fail(400, ApiErrorCode.ValidationError);
        }

        vault.Pins[(caller.UserId, subjectId)] = new ApiPin(kind, pin, Date);
        Send(new SyncEvent.MembershipChanged(vaultId, ApiMembershipReason.PinUpdated, subjectId), caller.UserId);
        return vault.Pins[(caller.UserId, subjectId)];
    }

    internal void Leave(Caller caller, ObjectId vaultId)
    {
        var vault = Known(vaultId, caller);
        if (vault.OwnerId == caller.UserId)
        {
            throw Fail(409, ApiErrorCode.OwnerCannotLeave);
        }

        var teams = SourcesOf(caller.UserId, vault).Where(source => source.PrincipalType == ApiPrincipalType.Team).Select(source => source.PrincipalId).ToList();
        if (teams.Count > 0)
        {
            throw new ApiException(409, ApiErrorCode.TeamMember) { TeamIds = teams };
        }

        vault.Access.RemoveAll(entry => entry.PrincipalType == ApiPrincipalType.User && entry.PrincipalId == caller.UserId);
        Reconcile(vault, ApiMembershipReason.MemberLeft);
    }

    internal ApiPage<ApiDirectoryMember> FindMembers(string? query, string? cursor, int? limit) => Page(
        Users.Values.Where(user => !_left.Contains(user.Id) && (Matches(query, user.Name) || Matches(query, user.Email)))
            .OrderBy(user => user.Name, StringComparer.Ordinal)
            .Select(user => new ApiDirectoryMember(user.Id, user.Name, user.Email, user.Bundle is not null)),
        cursor,
        limit);

    internal ApiPage<ApiDirectoryTeam> FindTeams(string? query, string? cursor, int? limit) => Page(
        _teams.Where(team => Matches(query, team.Name)).Select(team => new ApiDirectoryTeam(team.Id, team.Name, CountOf(team))), cursor, limit);

    private static bool Matches(string? query, string text) => text.Contains(query ?? "", StringComparison.OrdinalIgnoreCase);

    private static ApiPage<T> Page<T>(IEnumerable<T> all, string? cursor, int? limit)
    {
        var start = cursor is null ? 0 : int.Parse(cursor, null);
        var rest = all.Skip(start).ToList();
        var size = limit ?? DirectoryPageSize;
        return new ApiPage<T>([.. rest.Take(size)], rest.Count > size ? (start + size).ToString("d", null) : null);
    }

    private static FakeAccess EntryOf(FakeVault vault, ApiPrincipalType type, ObjectId id) =>
        vault.Access.Find(entry => entry.PrincipalType == type && entry.PrincipalId == id) ?? throw Fail(400, ApiErrorCode.NotFound);

    private FakeTeam TeamOf(ObjectId id) => _teams.Single(team => team.Id == id);

    private int CountOf(FakeTeam team) => team.Participants.Count(userId => !_left.Contains(userId));

    private ApiAccessEntry SetAccess(Caller caller, FakeVault vault, FakeAccess entry)
    {
        if (vault.Kind != ApiVaultKind.Shared)
        {
            throw Fail(400, ApiErrorCode.PersonalVault);
        }

        var isKnown = entry.PrincipalType == ApiPrincipalType.Team
            ? _teams.Any(team => team.Id == entry.PrincipalId)
            : Users.ContainsKey(entry.PrincipalId) && !_left.Contains(entry.PrincipalId) && entry.PrincipalId != vault.OwnerId;
        if (!isKnown)
        {
            throw Fail(400, ApiErrorCode.InvalidPrincipal);
        }

        var previous = vault.Access.Find(other => other.PrincipalType == entry.PrincipalType && other.PrincipalId == entry.PrincipalId);
        if ((entry.Role == ApiRole.Manager || previous?.Role == ApiRole.Manager) && vault.OwnerId != caller.UserId)
        {
            throw Fail(403, ApiErrorCode.OwnerOnly);
        }

        vault.Access.Remove(previous!);
        vault.Access.Add(entry);
        Reconcile(vault);
        EmitToManagers(vault, ApiMembershipReason.AccessChanged);
        return View(entry);
    }

    private ApiAccessEntry View(FakeAccess entry)
    {
        var team = entry.PrincipalType == ApiPrincipalType.Team ? TeamOf(entry.PrincipalId) : null;
        return new ApiAccessEntry(
            entry.PrincipalType, entry.PrincipalId, team?.Name ?? Users[entry.PrincipalId].Name, entry.Role, entry.AddedBy, Date,
            team is null ? null : CountOf(team));
    }

    private bool Covers(FakeAccess entry, ObjectId userId) =>
        entry.PrincipalType == ApiPrincipalType.Team ? TeamOf(entry.PrincipalId).Participants.Contains(userId) : entry.PrincipalId == userId;

    private List<ApiSource> SourcesOf(ObjectId userId, FakeVault vault) =>
        [.. vault.Access.Where(entry => Covers(entry, userId)).Select(entry => new ApiSource(entry.PrincipalType, entry.PrincipalId, View(entry).Name, entry.Role))];

    private void ReconcileAll()
    {
        foreach (var vault in Vaults.ToList())
        {
            Reconcile(vault);
        }
    }

    /// <summary>
    /// Makes the members what the owner, the people and the teams say (§6.5). When the owner is gone, the best active member
    /// takes over, or the vault goes (§9.5).
    /// </summary>
    private void Reconcile(FakeVault vault, ApiMembershipReason removal = ApiMembershipReason.MemberRemoved)
    {
        ObjectId? heir = null;
        if (_left.Contains(vault.OwnerId))
        {
            heir = vault.Members.Where(member => member.State == ApiMemberState.Active && RoleOf(member.UserId, vault) != ApiRole.Unknown)
                .MaxBy(member => RoleOf(member.UserId, vault))?.UserId;
            if (heir is null)
            {
                Drop(vault);
                return;
            }

            vault.OwnerId = heir.Value;
            vault.Access.RemoveAll(entry => entry.PrincipalType == ApiPrincipalType.User && entry.PrincipalId == heir);
            vault.RotationPending = true;
        }

        foreach (var member in vault.Members.Where(member => RoleOf(member.UserId, vault) == ApiRole.Unknown).ToList())
        {
            Remove(member, vault, removal);
        }

        foreach (var userId in Users.Keys.Where(userId => RoleOf(userId, vault) != ApiRole.Unknown))
        {
            var role = RoleOf(userId, vault);
            if (vault.Member(userId) is not { } member)
            {
                vault.Members.Add(new FakeMember(userId, role));
                EmitMembership(vault, ApiMembershipReason.MemberAdded, userId);
                if (Users[userId].Bundle is not null)
                {
                    EmitToManagers(vault, ApiMembershipReason.GrantNeeded, userId);
                }
            }
            else if (member.Role != role)
            {
                member.Role = role;
                EmitMembership(vault, ApiMembershipReason.RoleChanged, userId);
            }
        }

        if (heir is not null)
        {
            EmitMembership(vault, ApiMembershipReason.OwnerChanged, heir);
        }
    }

    private ApiRole RoleOf(ObjectId userId, FakeVault vault) =>
        _left.Contains(userId) ? ApiRole.Unknown
        : userId == vault.OwnerId ? ApiRole.Owner
        : vault.Access.Where(entry => Covers(entry, userId)).Select(entry => entry.Role).DefaultIfEmpty(ApiRole.Unknown).Max();

    private void Remove(FakeMember member, FakeVault vault, ApiMembershipReason reason)
    {
        vault.Members.Remove(member);
        vault.RotationPending |= member.WasGranted;
        foreach (var pair in vault.Pins.Keys.Where(pair => pair.Pinner == member.UserId || pair.Subject == member.UserId).ToList())
        {
            vault.Pins.Remove(pair);
        }

        EmitMembership(vault, reason, member.UserId);
    }

    private sealed record FakeTeam(ObjectId Id, string Name, HashSet<ObjectId> Participants);
}
