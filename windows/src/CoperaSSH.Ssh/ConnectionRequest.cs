using CoperaSSH.Core;
using CoperaSSH.Keys;

namespace CoperaSSH.Ssh;

/// <summary>A question to the server every <paramref name="Interval"/>; the link is dead after so many without an answer.</summary>
public sealed record Keepalive(TimeSpan Interval, int MaxMissed = 3)
{
    public static Keepalive Default { get; } = new(TimeSpan.FromSeconds(30));

    /// <summary>An interval of zero or less turns it off.</summary>
    public static Keepalive Off { get; } = new(TimeSpan.Zero);
}

/// <summary>What the shell starts with. The terminal reports later changes through <see cref="ITerminalChannel.Resize"/>.</summary>
public sealed record TerminalSize(int Columns = 80, int Rows = 24);

/// <summary>
/// A private key to sign in with. An encrypted one is unlocked with the stored passphrase, then by asking up to three
/// times. Key material stays in memory.
/// </summary>
public sealed class SshIdentity
{
    private readonly ParsedPrivateKey _key;

    public SshIdentity(string label, ParsedPrivateKey key, string? passphrase = null) =>
        (Label, _key, StoredPassphrase) = (label, key, passphrase);

    public string Label { get; }

    internal bool IsEncrypted => _key.IsEncrypted;

    internal string? StoredPassphrase { get; }

    /// <exception cref="SshKeyException">The text is not a key the app can read.</exception>
    public static SshIdentity FromKey(KeyItem key)
    {
        ArgumentNullException.ThrowIfNull(key);
        return new SshIdentity(key.Label, ParsedPrivateKey.Parse(key.PrivateKey), string.IsNullOrEmpty(key.Passphrase) ? null : key.Passphrase);
    }

    /// <summary>Some files ask for seconds of work. Cancelling does not wait for it.</summary>
    internal Task<SshPrivateKey> DecryptAsync(string? passphrase, CancellationToken cancellationToken) =>
        _key.DecryptAsync(passphrase, cancellationToken);
}

/// <summary>Everything one connection needs. Holds secrets: never logged.</summary>
public sealed record ConnectionRequest
{
    public const string TerminalType = "xterm-256color";

    public required string Host { get; init; }

    public int Port { get; init; } = EffectiveConfig.DefaultPort;

    public required string Username { get; init; }

    /// <summary>Answers the first password prompt silently, and the first keyboard-interactive one that asks for a password.</summary>
    public string? Password { get; init; }

    public SshIdentity? Identity { get; init; }

    /// <summary>Typed once, after the shell's first output. Not used by SFTP.</summary>
    public string? StartupCommand { get; init; }

    /// <summary>Allows SHA-1 key exchange and signatures, CBC ciphers and <c>ssh-rsa</c> for this host.</summary>
    public bool LegacyAlgorithms { get; init; }

    public Keepalive Keepalive { get; init; } = Keepalive.Default;

    /// <summary>For reaching the server up to its host key. Time spent on prompts does not count.</summary>
    public TimeSpan ConnectTimeout { get; init; } = TimeSpan.FromSeconds(15);

    public TerminalSize Terminal { get; init; } = new();

    public required IPromptResponder Prompts { get; init; }

    public override string ToString() => $"ConnectionRequest({HostKeys.DisplayName(Host, Port)})";
}
