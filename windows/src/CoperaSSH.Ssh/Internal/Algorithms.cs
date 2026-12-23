using Renci.SshNet;
using Renci.SshNet.Security;

namespace CoperaSSH.Ssh;

/// <summary>What is offered to the server.</summary>
internal static class Algorithms
{
    /// <summary>SHA-1 signatures and key exchange, and CBC: only with the host's legacy toggle.</summary>
    private static readonly string[] Legacy =
    [
        "diffie-hellman-group-exchange-sha1", "diffie-hellman-group14-sha1", "diffie-hellman-group1-sha1",
        "aes128-cbc", "aes192-cbc", "aes256-cbc", "3des-cbc", LegacyRsa, "ssh-dss",
    ];

    private const string LegacyRsa = "ssh-rsa";
    private const string CertificateMark = "-cert-v0";

    /// <summary>
    /// Host certificates are never offered: no certificate authority is stored, so the server must send its plain key.
    /// Types already known for the host go first, as OpenSSH does, or a server with several keys would look unknown.
    /// </summary>
    internal static void Apply(ConnectionInfo info, bool legacy, IEnumerable<string> knownKeyTypes)
    {
        foreach (var name in info.HostKeyAlgorithms.Keys.Where(name => name.Contains(CertificateMark, StringComparison.Ordinal)).ToList())
        {
            info.HostKeyAlgorithms.Remove(name);
        }

        foreach (var name in legacy ? [] : Legacy)
        {
            info.KeyExchangeAlgorithms.Remove(name);
            info.Encryptions.Remove(name);
            info.HostKeyAlgorithms.Remove(name);
        }

        var known = knownKeyTypes.SelectMany(SignatureNames).ToHashSet(StringComparer.Ordinal);
        var position = 0;
        foreach (var name in info.HostKeyAlgorithms.Keys.Where(known.Contains).ToList())
        {
            var algorithm = info.HostKeyAlgorithms[name];
            info.HostKeyAlgorithms.Remove(name);
            info.HostKeyAlgorithms.Insert(position++, name, algorithm);
        }
    }

    private static string[] SignatureNames(string keyType) =>
        keyType == LegacyRsa ? ["rsa-sha2-512", "rsa-sha2-256", LegacyRsa] : [keyType];

    /// <summary>A user key without the SHA-1 signature, unless the host allows it.</summary>
    internal sealed class UserKey(PrivateKeyFile file, bool legacy) : IPrivateKeySource, IDisposable
    {
        public IReadOnlyCollection<HostAlgorithm> HostKeyAlgorithms { get; } =
            [.. file.HostKeyAlgorithms.Where(algorithm => legacy || algorithm.Name != LegacyRsa)];

        public void Dispose() => file.Dispose();
    }
}
