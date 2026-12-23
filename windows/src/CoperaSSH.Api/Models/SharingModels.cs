using System.Text.Json.Serialization;
using CoperaSSH.Crypto;

namespace CoperaSSH.Api;

// docs/api-sharing.md, "Verifications"; docs/api.md, "Directory".

[JsonConverter(typeof(KebabEnumConverter<ApiVerificationStatus>))]
public enum ApiVerificationStatus
{
    Unknown,
    Pending,
    Accepted,
    Responded,
    Revealed,
    Completed,
    Declined,
    Cancelled,
    Expired,
}

/// <summary>
/// The optional security-code check between two members of a shared vault. The initiator plays the "owner" of
/// docs/E2E-vaults.md §7, the responder the "invitee"; <paramref name="Id"/> is the spec's <c>inviteId</c>.
/// </summary>
/// <param name="Round">Starts at 1 and grows on every reset. <c>respond</c>, <c>reveal</c> and <c>confirm</c> carry it.</param>
public sealed record ApiVerification(
    ObjectId Id, ObjectId VaultId, string VaultName, ObjectId InitiatorId, string InitiatorName, ObjectId ResponderId, string ResponderName,
    string InitiatorPublicKey, long Round, bool InitiatorConfirmed, bool ResponderConfirmed, ApiVerificationStatus Status, string CreatedAt,
    string ExpiresAt, string? ResponderPublicKey = null, string? Commitment = null, string? InitiatorNonce = null,
    string? ResponderNonce = null, string? RoundExpiresAt = null);

/// <summary><c>GET /verifications</c>: the open ones and those that ended in the last 7 days, newest first.</summary>
public sealed record ApiVerifications(IReadOnlyList<ApiVerification> Incoming, IReadOnlyList<ApiVerification> Outgoing);

/// <summary>An active, non-guest member of the caller's workspace.</summary>
public sealed record ApiDirectoryMember(ObjectId UserId, string Name, string Email, bool HasKeys);

/// <summary>A Copera team the caller can see.</summary>
public sealed record ApiDirectoryTeam(ObjectId TeamId, string Name, int MemberCount);

/// <summary>One page of a list; <paramref name="NextCursor"/> is <c>null</c> on the last one.</summary>
public sealed record ApiPage<T>(IReadOnlyList<T> Items, string? NextCursor = null);
