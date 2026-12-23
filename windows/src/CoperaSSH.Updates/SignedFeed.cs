using System.Text;
using System.Text.Json;
using CoperaSSH.Core;
using Org.BouncyCastle.Math.EC.Rfc8032;
using Velopack;

namespace CoperaSSH.Updates;

/// <summary>
/// The feed as published: one file, so that signature and contents always change together. The first line is the base64
/// Ed25519 signature of all the bytes after it, which are JSON (docs/windows-release.md). Fields this version does not know
/// are ignored; <c>format</c> grows only for a change that this version must not ignore.
/// </summary>
internal sealed class SignedFeed
{
    public const int Format = 1;
    public const string Kind = "windows-updates";

    private const int MaxBytes = 16 * 1024 * 1024;

    private readonly Dictionary<string, string> _contents;

    private SignedFeed(byte[] file, long release, VelopackAsset[] assets, Dictionary<string, string> contents) =>
        (File, Release, Assets, _contents) = (file, release, assets, contents);

    /// <summary>The bytes it was read from, signature included.</summary>
    public byte[] File { get; }

    /// <summary>Grows with every publication and withdrawal.</summary>
    public long Release { get; }

    public IReadOnlyList<VelopackAsset> Assets { get; }

    public static string FileName(string channel) => $"updates.{channel}.signed";

    public VelopackAsset? FullPackage(SemanticVersion version) =>
        Assets.FirstOrDefault(asset => asset.Type == VelopackAssetType.Full && asset.Version == version);

    /// <summary><see cref="PackageContents.Digest"/> of the full package of a version.</summary>
    public string? ContentsOf(SemanticVersion version) => _contents.GetValueOrDefault(version.ToString());

    /// <exception cref="FeedNotTrustedException">Not signed with this key, or not a feed of this app and channel.</exception>
    /// <exception cref="FeedTooNewException">Signed, in a later format.</exception>
    public static SignedFeed Read(byte[] file, string publicKey, string channel)
    {
        var payload = Verified(file, publicKey);
        try
        {
            using var json = JsonDocument.Parse(payload);
            var root = json.RootElement;
            if (root.GetProperty("kind").GetString() != Kind
                || root.GetProperty("app").GetString() != AppBrand.BundleId
                || root.GetProperty("channel").GetString() != channel)
            {
                throw new FeedNotTrustedException("Signed, but not a feed of this app and channel.");
            }

            var format = root.GetProperty("format").GetInt32();
            if (format > Format)
            {
                throw new FeedTooNewException($"Format {format}.");
            }

            var release = root.GetProperty("release").GetInt64();
            var feed = root.GetProperty("feed");
            _ = feed.GetProperty(nameof(VelopackAssetFeed.Assets)).GetArrayLength(); // Velopack takes a feed without them for an empty one.
            var assets = VelopackAssetFeed.FromJson(feed.GetRawText()).Assets;
            if (release <= 0 || !assets.All(IsComplete))
            {
                throw new FeedNotTrustedException("Signed, but incomplete.");
            }

            var contents = root.GetProperty("contents").EnumerateObject().ToDictionary(entry => entry.Name, entry => entry.Value.GetString()!);
            return new SignedFeed(file, release, assets, contents);
        }
        catch (Exception error) when (error is JsonException or KeyNotFoundException or InvalidOperationException or FormatException or ArgumentException)
        {
            throw new FeedNotTrustedException($"Signed, but not readable: {error.GetType().Name}.");
        }
    }

    /// <summary>The bytes after the signature, once it is known to be right.</summary>
    internal static ReadOnlyMemory<byte> Verified(byte[] file, string publicKey)
    {
        var end = file.AsSpan(0, Math.Min(file.Length, 200)).IndexOf((byte)'\n');
        var signature = new byte[Ed25519.SignatureSize];
        if (file.Length > MaxBytes
            || end < 0
            || !Convert.TryFromBase64String(Encoding.ASCII.GetString(file, 0, end), signature, out var length)
            || length != signature.Length)
        {
            throw new FeedNotTrustedException("No signature.");
        }

        var start = end + 1;
        return Ed25519.Verify(signature, 0, Convert.FromBase64String(publicKey), 0, file, start, file.Length - start)
            ? file.AsMemory(start)
            : throw new FeedNotTrustedException("Wrong signature.");
    }

    /// <summary>The name becomes a file name on this computer.</summary>
    private static bool IsComplete(VelopackAsset asset) =>
        asset is { Version: not null, SHA256.Length: 64, Size: > 0, FileName.Length: > 0 }
        && asset.FileName.EndsWith(".nupkg", StringComparison.Ordinal)
        && asset.FileName.All(letter => char.IsAsciiLetterOrDigit(letter) || letter is '.' or '-' or '_');
}
