using System.Text.Json.Serialization;
using CoperaSSH.Crypto;

namespace CoperaSSH.Api;

/// <summary>One notification of <c>/events</c> (docs/api.md, "SSE").</summary>
public abstract record SyncEvent
{
    private SyncEvent()
    {
    }

    /// <summary>The stream opened.</summary>
    public sealed record Connected : SyncEvent;

    /// <summary>The stream dropped; the client reconnects on its own.</summary>
    public sealed record Disconnected : SyncEvent;

    /// <summary>A vault's <c>changeSeq</c> moved: pull its changes.</summary>
    public sealed record VaultChanged(ObjectId VaultId, long ChangeSeq) : SyncEvent;

    /// <summary>Vault metadata or membership changed: fetch the vault list again.</summary>
    public sealed record MembershipChanged(ObjectId VaultId, ApiMembershipReason Reason, ObjectId? UserId = null) : SyncEvent;

    /// <summary>A verification the caller is part of changed.</summary>
    public sealed record VerificationChanged(ObjectId Id, ObjectId VaultId, ApiVerificationStatus Status, long Round) : SyncEvent;

    /// <summary>A pairing request of the account changed.</summary>
    public sealed record PairingChanged(ApiPairingRequest Request) : SyncEvent;
}

[JsonConverter(typeof(KebabEnumConverter<ApiMembershipReason>))]
public enum ApiMembershipReason
{
    Unknown,
    Created,
    Updated,
    Deleted,
    AccessChanged,
    MemberAdded,
    GrantNeeded,
    MemberGranted,
    MemberRemoved,
    MemberLeft,
    RoleChanged,
    PinUpdated,
    Rotated,
    OwnerChanged,
}
