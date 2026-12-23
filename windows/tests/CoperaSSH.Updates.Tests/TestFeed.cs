using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using CoperaSSH.Core;
using Org.BouncyCastle.Math.EC.Rfc8032;

namespace CoperaSSH.Updates.Tests;

/// <summary>Signs feeds with a key made for the test, and makes small packages.</summary>
internal sealed class TestFeed
{
    public const string Channel = "win-x64";

    private readonly byte[] _secret = RandomNumberGenerator.GetBytes(Ed25519.SecretKeySize);

    public TestFeed()
    {
        var open = new byte[Ed25519.PublicKeySize];
        Ed25519.GeneratePublicKey(_secret, 0, open, 0);
        PublicKey = Convert.ToBase64String(open);
    }

    public string PublicKey { get; }

    /// <summary>What a package "file" of the feed contains unless a test says otherwise.</summary>
    public static byte[] Bytes(string version, string kind) => Encoding.UTF8.GetBytes($"{version} {kind}");

    public byte[] Sign(string payload)
    {
        var message = Encoding.UTF8.GetBytes(payload);
        var signature = new byte[Ed25519.SignatureSize];
        Ed25519.Sign(_secret, 0, message, 0, message.Length, signature, 0);
        return [.. Encoding.ASCII.GetBytes(Convert.ToBase64String(signature) + "\n"), .. message];
    }

    /// <param name="entries">"F1.0.0 D1.0.1": full and delta packages.</param>
    /// <param name="release">Its number.</param>
    /// <param name="full">The bytes of every full package, when they matter.</param>
    /// <param name="contents">The digest of the files of every full package, when it matters.</param>
    /// <param name="change">Last changes to the JSON.</param>
    public byte[] Make(string entries, long release = 1, byte[]? full = null, string? contents = null, Action<JsonObject>? change = null)
    {
        var parts = entries.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        var json = JsonSerializer.SerializeToNode(new
        {
            format = 1,
            kind = SignedFeed.Kind,
            app = AppBrand.BundleId,
            channel = Channel,
            release,
            feed = new { Assets = parts.Select(Asset) },
            contents = parts.Where(e => e[0] == 'F').ToDictionary(e => e[1..], _ => contents ?? new string('0', 64)),
        })!.AsObject();
        change?.Invoke(json);
        return Sign(json.ToJsonString());

        object Asset(string entry)
        {
            var kind = entry[0] == 'F' ? "full" : "delta";
            var bytes = kind == "full" && full is not null ? full : Bytes(entry[1..], kind);
            return new
            {
                PackageId = AppBrand.BundleId,
                Version = entry[1..],
                Type = entry[0] == 'F' ? "Full" : "Delta",
                FileName = $"{AppBrand.BundleId}-{entry[1..]}-win-x64-{kind}.nupkg",
                SHA1 = "",
                SHA256 = Convert.ToHexString(SHA256.HashData(bytes)),
                Size = bytes.Length,
            };
        }
    }

    public SignedFeed Read(byte[] file) => SignedFeed.Read(file, PublicKey, Channel);

    public static byte[] Zip(CompressionLevel level, params (string Name, string Text)[] entries)
    {
        var bytes = new MemoryStream();
        using (var zip = new ZipArchive(bytes, ZipArchiveMode.Create, leaveOpen: true))
        {
            foreach (var (name, text) in entries)
            {
                using var content = zip.CreateEntry(name, level).Open();
                content.Write(Encoding.UTF8.GetBytes(text));
            }
        }

        return bytes.ToArray();
    }
}
