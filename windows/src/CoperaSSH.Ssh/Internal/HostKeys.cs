using System.Buffers.Binary;
using System.Text;
using CoperaSSH.Core;

namespace CoperaSSH.Ssh;

/// <summary>What the known-hosts store says about a presented key.</summary>
internal abstract record HostKeyVerdict
{
    internal sealed record Trusted : HostKeyVerdict;

    internal sealed record Unknown(bool OtherTypesKnown) : HostKeyVerdict;

    internal sealed record Changed(KnownHostEntry Stored) : HostKeyVerdict;
}

internal static class HostKeys
{
    /// <summary>A key of the same type but with other contents is a change. A type never seen before is unknown, as in OpenSSH.</summary>
    internal static HostKeyVerdict Check(IReadOnlyList<KnownHostEntry> known, ReadOnlySpan<byte> presented)
    {
        var (type, key) = (WireType(presented), Convert.ToBase64String(presented));
        var sameType = known.Where(entry => entry.KeyType == type).ToList();
        if (sameType.Exists(entry => entry.PublicKey == key))
        {
            return new HostKeyVerdict.Trusted();
        }

        return sameType.Count > 0 ? new HostKeyVerdict.Changed(sameType[0]) : new HostKeyVerdict.Unknown(known.Count > 0);
    }

    /// <summary>The type name a key blob starts with; empty when the blob is malformed.</summary>
    internal static string WireType(ReadOnlySpan<byte> blob)
    {
        if (blob.Length < 4)
        {
            return "";
        }

        var length = BinaryPrimitives.ReadUInt32BigEndian(blob);
        return length <= blob.Length - 4 ? Encoding.ASCII.GetString(blob.Slice(4, (int)length)) : "";
    }

    internal static string DisplayType(string wireType) => wireType switch
    {
        "ssh-ed25519" or "sk-ssh-ed25519@openssh.com" => "ED25519",
        "ssh-rsa" => "RSA",
        "ssh-dss" => "DSA",
        _ when wireType.StartsWith("ecdsa-sha2-", StringComparison.Ordinal)
            || wireType.StartsWith("sk-ecdsa-", StringComparison.Ordinal) => "ECDSA",
        _ => wireType.ToUpperInvariant(),
    };

    internal static string DisplayName(string host, int port) =>
        port == EffectiveConfig.DefaultPort ? host : $"[{host}]:{port}";
}
