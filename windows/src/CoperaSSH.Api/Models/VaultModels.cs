using System.Text.Json.Serialization;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Api;

// docs/api-sharing.md: vaults, access, members, grants, pins, rotation.

[JsonConverter(typeof(KebabEnumConverter<ApiVaultKind>))]
public enum ApiVaultKind
{
    Unknown,
    Personal,
    Shared,
}

/// <summary>Effective role in a vault, lowest first.</summary>
[JsonConverter(typeof(KebabEnumConverter<ApiRole>))]
public enum ApiRole
{
    Unknown,
    Viewer,
    Editor,
    Manager,
    Owner,
}

public static class ApiRoleExtensions
{
    /// <summary>May change access, grant and rotate.</summary>
    public static bool IsManagerOrAbove(this ApiRole role) => role >= ApiRole.Manager;

    /// <summary>May write items.</summary>
    public static bool CanWrite(this ApiRole role) => role >= ApiRole.Editor;
}

[JsonConverter(typeof(KebabEnumConverter<ApiMemberState>))]
public enum ApiMemberState
{
    Unknown,

    /// <summary>No grant yet: someone who can grant must open the app.</summary>
    Pending,

    /// <summary>Holds the vault key at the current version.</summary>
    Active,
}

[JsonConverter(typeof(KebabEnumConverter<ApiPrincipalType>))]
public enum ApiPrincipalType
{
    Unknown,
    User,
    Team,
}

/// <summary>The label a pin is sealed under (docs/E2E-vaults.md §7.5).</summary>
[JsonConverter(typeof(KebabEnumConverter<ApiPinKind>))]
public enum ApiPinKind
{
    Unknown,
    Verified,
    Tofu,
}

public sealed record ApiVaultGrant(ObjectId UserId, long KeyVersion, ObjectId GranterId, string EphemeralPublicKey, string Wrap);

/// <summary>The caller's pin about one member.</summary>
public sealed record ApiPin(ApiPinKind Kind, string Pin, string UpdatedAt);

/// <summary>Why a person is a member: a direct entry, or a team.</summary>
public sealed record ApiSource(ApiPrincipalType PrincipalType, ObjectId PrincipalId, string Name, ApiRole Role);

/// <param name="UserId">The workspace member.</param>
/// <param name="Name">Their name.</param>
/// <param name="Email">Their email.</param>
/// <param name="Role">Highest across <paramref name="Sources"/>.</param>
/// <param name="State">Whether they hold the vault key.</param>
/// <param name="Sources">Empty for an owner without an entry.</param>
/// <param name="JoinedAt">RFC 3339.</param>
/// <param name="IdentityPublicKey"><c>null</c>: they have not set up encryption yet.</param>
/// <param name="GrantedAt">RFC 3339.</param>
/// <param name="Grant">Only in the caller's own record.</param>
/// <param name="Pin">The caller's pin about this member; <c>null</c> in the caller's own record.</param>
public sealed record ApiMember(
    ObjectId UserId, string Name, string Email, ApiRole Role, ApiMemberState State, IReadOnlyList<ApiSource> Sources, string JoinedAt,
    string? IdentityPublicKey = null, string? GrantedAt = null, ApiVaultGrant? Grant = null, ApiPin? Pin = null);

/// <param name="Id">The vault.</param>
/// <param name="Name">Server-visible name.</param>
/// <param name="Kind">Personal vaults cannot be shared.</param>
/// <param name="OwnerId">The owner.</param>
/// <param name="KeyVersion">Current version of the vault key.</param>
/// <param name="ChangeSeq">Where <c>changes</c> ends now.</param>
/// <param name="RotationPending">Someone lost access: a manager's app must rotate the key.</param>
/// <param name="MemberCount">Members in any state.</param>
/// <param name="PendingCount">Members waiting for a grant.</param>
/// <param name="CreatedAt">RFC 3339.</param>
/// <param name="UpdatedAt">RFC 3339.</param>
/// <param name="Me">The caller's own member record.</param>
public sealed record ApiVault(
    ObjectId Id, string Name, ApiVaultKind Kind, ObjectId OwnerId, long KeyVersion, long ChangeSeq, bool RotationPending, int MemberCount,
    int PendingCount, string CreatedAt, string UpdatedAt, ApiMember Me)
{
    public Vault ToModel() => new(Id, Name, Kind == ApiVaultKind.Personal ? VaultKind.Personal : VaultKind.Shared);
}

/// <summary><c>POST /vaults</c> ✱</summary>
public sealed record ApiCreateVaultRequest(ObjectId Id, string Name, ApiVaultKind Kind, ApiVaultGrant Grant);

/// <summary>One person or team with access to a shared vault.</summary>
/// <param name="MemberCount">People in the team; <c>null</c> for a person.</param>
public sealed record ApiAccessEntry(
    ApiPrincipalType PrincipalType, ObjectId PrincipalId, string Name, ApiRole Role, ObjectId AddedBy, string AddedAt, int? MemberCount = null);

/// <summary><c>PUT /vaults/:id/access</c> ✱</summary>
public sealed record ApiPutAccessRequest(ApiPrincipalType PrincipalType, ObjectId PrincipalId, ApiRole Role);

public sealed record ApiRotateItem(string Id, long BaseRev, string Blob);

/// <summary>
/// <c>POST /vaults/:id/rotate</c> ✱. <paramref name="Grants"/> and <paramref name="PendingUserIds"/> together are exactly the
/// active members.
/// </summary>
/// <param name="PendingUserIds">Active members whose identity key changed: they go back to pending.</param>
public sealed record ApiRotateVaultRequest(
    long FromKeyVersion, long KeyVersion, IReadOnlyList<ApiVaultGrant> Grants, IReadOnlyList<ObjectId> PendingUserIds,
    IReadOnlyList<ApiRotateItem> Items);

public sealed record ApiRotateVaultResponse(long KeyVersion, long ChangeSeq);
