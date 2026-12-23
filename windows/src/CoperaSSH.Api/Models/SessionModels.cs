using System.Text.Json.Serialization;
using CoperaSSH.Crypto;

namespace CoperaSSH.Api;

// docs/api.md, "Session and devices". Dates stay RFC 3339 strings: only the UI reads them.

[JsonConverter(typeof(KebabEnumConverter<ApiPlatform>))]
public enum ApiPlatform
{
    Unknown,
    Macos,
    Windows,
}

/// <summary><c>GET /session</c>: who this sign-in belongs to. One Copera workspace member per sign-in.</summary>
/// <param name="UserId">The workspace member id: the account of docs/E2E.md.</param>
/// <param name="WorkspaceId">The workspace chosen on Copera's consent page.</param>
/// <param name="WorkspaceName">Its name.</param>
/// <param name="Name">The member's name.</param>
/// <param name="Email">The member's email.</param>
/// <param name="HasKeys">Encryption was set up for this member, on any device.</param>
/// <param name="DeviceId">The device bound to this sign-in; <c>null</c> until <c>POST /devices</c>.</param>
public sealed record ApiSession(
    ObjectId UserId, ObjectId WorkspaceId, string WorkspaceName, string Name, string Email, bool HasKeys, ObjectId? DeviceId = null);

/// <summary><c>POST /devices</c>: binds this sign-in to a device.</summary>
/// <param name="Name">User-visible device name.</param>
/// <param name="AppVersion">At most 32 characters.</param>
/// <param name="DeviceId">The id this computer kept: the same member signing in again keeps its device and key grant.</param>
public sealed record ApiBindDeviceRequest(string Name, string? AppVersion = null, ObjectId? DeviceId = null)
{
    public ApiPlatform Platform { get; } = ApiPlatform.Windows;
}

/// <param name="Id">The device.</param>
/// <param name="Name">User-visible name.</param>
/// <param name="Platform">What it runs.</param>
/// <param name="LastSeenAt">RFC 3339.</param>
/// <param name="CreatedAt">RFC 3339.</param>
/// <param name="Current">The device of the session that asked.</param>
/// <param name="HasGrant">It can open the account's keys.</param>
/// <param name="SignedIn">It has a live sign-in.</param>
/// <param name="AppVersion">The version it last reported.</param>
public sealed record ApiDevice(
    ObjectId Id, string Name, ApiPlatform Platform, string LastSeenAt, string CreatedAt, bool Current, bool HasGrant, bool SignedIn,
    string? AppVersion = null);
