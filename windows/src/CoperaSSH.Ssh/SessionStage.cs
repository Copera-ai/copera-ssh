namespace CoperaSSH.Ssh;

/// <summary>Where a connection is. It only moves forward; <see cref="Failed"/> and <see cref="Closed"/> are final.</summary>
public abstract record SessionStage
{
    private SessionStage()
    {
    }

    public bool IsFinal => Rank == FinalRank;

    /// <summary>The failure when the stage is <see cref="Failed"/>.</summary>
    public SshFailure? Failure => (this as Failed)?.Reason;

    internal abstract int Rank { get; }

    private const int FinalRank = 6;

    /// <summary>Looking the host name up. A key passphrase is asked here too, before any network use.</summary>
    public sealed record Resolving : SessionStage
    {
        internal override int Rank => 0;
    }

    public sealed record Connecting(string Address) : SessionStage
    {
        internal override int Rank => 1;
    }

    /// <summary>The server presented its key. A known key passes silently, an unknown one goes to the prompts.</summary>
    public sealed record HostKey(string KeyType, string Fingerprint) : SessionStage
    {
        internal override int Rank => 2;
    }

    /// <summary><c>publickey</c>, <c>password</c> or <c>keyboard-interactive</c>.</summary>
    public sealed record Authenticating(string Method) : SessionStage
    {
        internal override int Rank => 3;
    }

    public sealed record Authenticated : SessionStage
    {
        internal override int Rank => 4;
    }

    /// <summary>The shell (or SFTP) is open.</summary>
    public sealed record Ready : SessionStage
    {
        internal override int Rank => 5;
    }

    public sealed record Failed(SshFailure Reason) : SessionStage
    {
        internal override int Rank => FinalRank;
    }

    /// <summary>The shell ended, or the user disconnected. The exit status is <c>null</c> when the server sent none.</summary>
    public sealed record Closed(int? ExitCode) : SessionStage
    {
        internal override int Rank => FinalRank;
    }
}
