using CoperaSSH.Core;

namespace CoperaSSH.Ssh;

/// <summary>Why a connection failed or ended. <see cref="Description"/> is fit for the user and never holds a secret.</summary>
public abstract record SshFailure
{
    private SshFailure()
    {
    }

    public abstract string Description { get; }

    /// <summary>Turning on the host's legacy-algorithms toggle may fix it.</summary>
    public bool SuggestsLegacyAlgorithms => this is Negotiation;

    /// <summary>Network trouble, worth an automatic reconnect; a decision or a wrong credential is not.</summary>
    public bool IsTransient => this is Timeout or ClosedByRemote or KeepaliveTimeout or Unreachable or Refused;

    public sealed override string ToString() => Description;

    public sealed record Dns(string Host) : SshFailure
    {
        public override string Description => $"Could not resolve {Host}";
    }

    public sealed record Refused(string Host, int Port) : SshFailure
    {
        public override string Description => $"Connection to {Host} port {Port} was refused";
    }

    public sealed record Unreachable(string Reason) : SshFailure
    {
        public override string Description => $"Host unreachable: {Reason}";
    }

    public sealed record Timeout : SshFailure
    {
        public override string Description => "Connection timed out";
    }

    /// <summary><paramref name="Methods"/> is what the server accepts; it may be empty.</summary>
    public sealed record AuthFailed(ValueList<string> Methods) : SshFailure
    {
        public override string Description =>
            "Authentication failed" + (Methods.Count == 0 ? "" : $" ({string.Join(", ", Methods)})");
    }

    /// <summary>Blocking: the server's key differs from the stored one. It is never replaced without the user.</summary>
    public sealed record HostKeyChanged(HostKeyChange Change) : SshFailure
    {
        public override string Description => $"The host key for {Change.Host} has changed";
    }

    public sealed record HostKeyRejected : SshFailure
    {
        public override string Description => "Host key not accepted";
    }

    /// <summary>No algorithm in common. <paramref name="What"/> is for example <c>key exchange algorithm</c>.</summary>
    public sealed record Negotiation(string What, ValueList<string> Offer) : SshFailure
    {
        public override string Description =>
            $"No matching {What}" + (Offer.Count == 0 ? "" : $"; the server offers {string.Join(", ", Offer)}");
    }

    public sealed record ClosedByRemote : SshFailure
    {
        public override string Description => "Connection closed by the remote host";
    }

    public sealed record KeepaliveTimeout : SshFailure
    {
        public override string Description => "The server stopped responding";
    }

    public sealed record Cancelled : SshFailure
    {
        public override string Description => "Cancelled";
    }

    /// <summary>Something on this side, before the server was involved, such as a key that cannot be unlocked.</summary>
    public sealed record Setup(string Reason) : SshFailure
    {
        public override string Description => Reason;
    }

    public sealed record Other(string Reason) : SshFailure
    {
        public override string Description => $"The connection failed: {Reason}";
    }
}

/// <summary>Details for the changed-host-key dialog.</summary>
/// <param name="Host"><c>host</c>, or <c>[host]:port</c> when the port is not 22.</param>
/// <param name="KeyType">For display: <c>ED25519</c>, <c>ECDSA</c>, <c>RSA</c>.</param>
/// <param name="ExpectedFingerprint">Of the stored key.</param>
/// <param name="PresentedFingerprint">Of the key the server sent now.</param>
/// <param name="StoredEntry">What "Replace key and connect" removes. <c>null</c> when the user had only just accepted the key.</param>
public sealed record HostKeyChange(
    string Host, string KeyType, string ExpectedFingerprint, string PresentedFingerprint, KnownHostEntry? StoredEntry);

/// <summary>Carries a classified failure through the connect code.</summary>
internal sealed class SshFailureException(SshFailure failure, Exception? inner = null) : Exception(failure.Description, inner)
{
    public SshFailure Failure { get; } = failure;
}
