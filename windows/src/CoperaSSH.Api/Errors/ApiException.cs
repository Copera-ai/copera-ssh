using System.Net;
using System.Net.Http.Headers;
using System.Text.Json;
using CoperaSSH.Crypto;

namespace CoperaSSH.Api;

/// <summary>
/// The <c>code</c> of Copera's error answers (docs/api.md, "Errors"). Copera has no 404 or 410, so callers look at the code
/// and not at the HTTP status.
/// </summary>
public enum ApiErrorCode
{
    Unknown,
    ValidationError,
    Unauthorized,
    Forbidden,
    FeatureDisabled,
    DeviceNotRegistered,
    PayloadTooLarge,
    NotFound,
    RateLimited,
    InvalidKeyProof,
    KeysExist,
    KeysNotSetUp,
    InvalidKey,
    PairingState,
    PairingExpired,
    CommitmentMismatch,
    VaultExists,
    PersonalVaultExists,
    PersonalVault,
    InvalidGrant,
    OwnerOnly,
    ManagerOnly,
    PendingMember,
    InvalidPrincipal,
    MemberState,
    RotationPending,
    TeamMember,
    OwnerCannotLeave,
    VerificationOpen,
    VerificationState,
    VerificationExpired,
    ReadOnly,
    VersionConflict,
    KeyVersionMismatch,
    RotationMismatch,
    LimitExceeded,
    WriteConflict,
}

/// <summary>One stale item of a <c>VERSION_CONFLICT</c> on a batch or a rotation.</summary>
public sealed record ApiRevConflict(string Id, long Rev);

/// <summary>The server refused a call. The message is a sentence for the user.</summary>
public sealed class ApiException : Exception
{
    private static readonly UpperSnakeEnumConverter<ApiErrorCode> Codes = new();

    public ApiException(int status, ApiErrorCode code = ApiErrorCode.Unknown, string? serverMessage = null)
    {
        Status = status;
        Code = code;
        ServerMessage = serverMessage;
    }

    public int Status { get; }

    public ApiErrorCode Code { get; }

    /// <summary>The server's own text, for logs.</summary>
    public string? ServerMessage { get; }

    /// <summary><c>VERSION_CONFLICT</c> on one item: its current rev; 0 when it does not exist.</summary>
    public long? Rev { get; init; }

    /// <summary><c>KEY_VERSION_MISMATCH</c>: the vault's current key version.</summary>
    public long? KeyVersion { get; init; }

    /// <summary><c>VERSION_CONFLICT</c> on a batch or a rotation.</summary>
    public IReadOnlyList<ApiRevConflict> Conflicts { get; init; } = [];

    /// <summary><c>TEAM_MEMBER</c>: the teams the membership also comes from.</summary>
    public IReadOnlyList<ObjectId> TeamIds { get; init; } = [];

    /// <summary><c>VERIFICATION_OPEN</c>: the open one.</summary>
    public ObjectId? VerificationId { get; init; }

    /// <summary><c>LIMIT_EXCEEDED</c>: <c>items</c>, <c>bytes</c>, <c>access</c>, <c>vaults</c> or <c>rows</c>.</summary>
    public string? Limit { get; init; }

    /// <summary>The server's <c>Retry-After</c>.</summary>
    public TimeSpan? RetryAfter { get; init; }

    public override string Message => ErrorMessages.For(this);

    /// <summary>Reads each field on its own: one the server sends in another shape must not hide the code.</summary>
    internal static ApiException From(HttpStatusCode status, ReadOnlySpan<byte> body, TimeSpan? retryAfter)
    {
        var json = ApiJson.TryDecode<JsonElement>(body);
        var isObject = json.ValueKind == JsonValueKind.Object;

        JsonElement Field(string name, JsonValueKind kind) =>
            isObject && json.TryGetProperty(name, out var value) && value.ValueKind == kind ? value : default;

        string? Text(string name) => Field(name, JsonValueKind.String) is { ValueKind: JsonValueKind.String } value ? value.GetString() : null;

        long? Integer(string name) =>
            Field(name, JsonValueKind.Number) is { ValueKind: JsonValueKind.Number } value && value.TryGetInt64(out var number) ? number : null;

        IEnumerable<JsonElement> List(string name) =>
            Field(name, JsonValueKind.Array) is { ValueKind: JsonValueKind.Array } value ? value.EnumerateArray() : [];

        return new ApiException((int)status, Text("code") is { } code ? Codes.Parse(code) : ApiErrorCode.Unknown, Text("message"))
        {
            Rev = Integer("rev"),
            KeyVersion = Integer("keyVersion"),
            Conflicts = [.. List("conflicts").Select(Conflict).OfType<ApiRevConflict>()],
            TeamIds =
            [
                .. List("teamIds").Where(id => id.ValueKind == JsonValueKind.String)
                    .Select(id => ObjectId.TryParse(id.GetString(), out var teamId) ? teamId : (ObjectId?)null).OfType<ObjectId>(),
            ],
            VerificationId = ObjectId.TryParse(Text("verificationId"), out var verificationId) ? verificationId : null,
            Limit = Text("limit"),
            RetryAfter = retryAfter,
        };
    }

    /// <summary>Seconds or an HTTP date. Never negative.</summary>
    internal static TimeSpan? ParseRetryAfter(HttpResponseHeaders headers, DateTimeOffset now)
    {
        var delay = headers.RetryAfter is { } value ? value.Delta ?? value.Date - now : null;
        return delay < TimeSpan.Zero ? TimeSpan.Zero : delay;
    }

    private static ApiRevConflict? Conflict(JsonElement entry) =>
        entry.ValueKind == JsonValueKind.Object
        && entry.TryGetProperty("id", out var id) && id.ValueKind == JsonValueKind.String
        && entry.TryGetProperty("rev", out var rev) && rev.ValueKind == JsonValueKind.Number && rev.TryGetInt64(out var number)
            ? new ApiRevConflict(id.GetString()!, number)
            : null;
}
