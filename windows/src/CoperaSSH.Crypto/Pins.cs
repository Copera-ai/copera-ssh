using System.Security.Cryptography;

namespace CoperaSSH.Crypto;

/// <summary>Trust level of a pin. The seal label, not a server field, carries it.</summary>
public enum PinKind
{
    /// <summary>Written after a security-code comparison (§7). Label <c>pin</c>.</summary>
    Verified,

    /// <summary>Written automatically the first time a subject's key is needed (§7.6). Label <c>pin-tofu</c>.</summary>
    Tofu,
}

public enum PinStatus
{
    Matches,

    /// <summary>"[name]'s security key changed": stop granting to them and accepting grants from them.</summary>
    KeyChanged,
}

/// <summary>
/// Pins (docs/E2E.md §7.5): <c>seal(wrapKey of the pinning user, L, vaultId ‖ subjectUserId, IK_pub)</c>.
/// </summary>
public static class Pin
{
    public const int SealedSize = Seal.Overhead + Protocol.PublicKeySize;

    /// <summary>Parses the API's <c>kind</c> string; anything else is <c>invalid-input</c>.</summary>
    public static PinKind ParseKind(string value) => value switch
    {
        "verified" => PinKind.Verified,
        "tofu" => PinKind.Tofu,
        _ => throw VaultCryptoException.InvalidInput("unknown pin kind"),
    };

    /// <summary>The API's <c>kind</c> string.</summary>
    public static string NameOf(PinKind kind) => kind == PinKind.Verified ? "verified" : "tofu";

    public static byte[] Create(
        PinKind kind, AccountKey accountKey, ObjectId vaultId, ObjectId subjectUserId, ReadOnlySpan<byte> subjectPublicKey) =>
        Create(kind, accountKey, vaultId, subjectUserId, subjectPublicKey, testNonce: null);

    /// <summary>
    /// The pinned 65-byte identity public key. A pin of the other kind fails with <c>authentication</c>.
    /// </summary>
    public static byte[] Open(ReadOnlySpan<byte> pin, PinKind kind, AccountKey accountKey, ObjectId vaultId, ObjectId subjectUserId)
    {
        ArgumentNullException.ThrowIfNull(accountKey);
        using var key = Seal.Open(pin, accountKey.WrapKey, LabelOf(kind), Context(vaultId, subjectUserId));
        return P256PublicKey.Validate(key.Span);
    }

    /// <summary>Compares a pinned key with the user's currently published <c>identityPublicKey</c>.</summary>
    public static PinStatus Status(ReadOnlySpan<byte> pinnedPublicKey, ReadOnlySpan<byte> publishedPublicKey) =>
        CryptographicOperations.FixedTimeEquals(pinnedPublicKey, publishedPublicKey) ? PinStatus.Matches : PinStatus.KeyChanged;

    internal static byte[] Create(
        PinKind kind, AccountKey accountKey, ObjectId vaultId, ObjectId subjectUserId, ReadOnlySpan<byte> subjectPublicKey, byte[]? testNonce)
    {
        ArgumentNullException.ThrowIfNull(accountKey);
        return Seal.Protect(
            P256PublicKey.Validate(subjectPublicKey), accountKey.WrapKey, LabelOf(kind), Context(vaultId, subjectUserId), testNonce);
    }

    internal static SealLabel LabelOf(PinKind kind) => kind switch
    {
        PinKind.Verified => SealLabel.Pin,
        PinKind.Tofu => SealLabel.PinTofu,
        _ => throw new ArgumentOutOfRangeException(nameof(kind)),
    };

    private static byte[] Context(ObjectId vaultId, ObjectId subjectUserId) => [.. vaultId.ToByteArray(), .. subjectUserId.ToByteArray()];
}
