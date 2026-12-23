namespace CoperaSSH.Ssh;

/// <summary>A secret the connection needs from the user.</summary>
public abstract record AuthPrompt
{
    private AuthPrompt()
    {
    }

    /// <summary>The last answer to the same prompt was wrong.</summary>
    public bool IsRetry { get; init; }

    public sealed record Password(string User, string Host) : AuthPrompt;

    public sealed record Passphrase(string KeyLabel) : AuthPrompt;

    /// <summary>One question of the server (PAM, 2FA). Texts come from the server: show them as plain text.</summary>
    /// <param name="User">Who is signing in.</param>
    /// <param name="Host">The server.</param>
    /// <param name="Text">For example <c>Verification code:</c>.</param>
    /// <param name="Instruction">What the server says above its questions; often empty.</param>
    /// <param name="Echo">The server allows showing what is typed.</param>
    public sealed record KeyboardInteractive(string User, string Host, string Text, string Instruction, bool Echo) : AuthPrompt;
}

/// <summary>The unknown-host question.</summary>
/// <param name="Host"><c>host</c>, or <c>[host]:port</c> when the port is not 22.</param>
/// <param name="KeyType">For display: <c>ED25519</c>, <c>ECDSA</c>, <c>RSA</c>.</param>
/// <param name="Fingerprint"><c>SHA256:…</c>.</param>
/// <param name="OtherTypesKnown">
/// Keys of other types are stored for this host but the server did not offer them. Worth a warning in the dialog.
/// </param>
public sealed record UnknownHostKey(string Host, string KeyType, string Fingerprint, bool OtherTypesKnown = false);

public enum HostKeyDecision
{
    /// <summary>Stop the connection.</summary>
    Reject,

    /// <summary>Accept for this connection only.</summary>
    TrustOnce,

    /// <summary>Accept, and store the key once authentication succeeds.</summary>
    TrustAndSave,
}

/// <summary>
/// Answers the questions of one connection. Passwords and passphrases of the vault are tried first, so this is asked
/// for retries, missing secrets and everything interactive. Called on a background thread: move to the UI thread
/// yourself. The token is cancelled when the connection stops waiting; close the dialog then.
/// </summary>
public interface IPromptResponder
{
    /// <summary><c>null</c> cancels the connection.</summary>
    Task<string?> RespondAsync(AuthPrompt prompt, CancellationToken cancellationToken);

    Task<HostKeyDecision> ConfirmHostKeyAsync(UnknownHostKey key, CancellationToken cancellationToken);
}
