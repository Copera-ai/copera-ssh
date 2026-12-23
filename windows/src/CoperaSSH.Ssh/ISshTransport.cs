namespace CoperaSSH.Ssh;

/// <summary>Opens connections. One per app; disposing it ends every connection it opened.</summary>
public interface ISshTransport : IAsyncDisposable
{
    /// <summary>Starts connecting and returns at once. Failures arrive as the final stage, never as an exception.</summary>
    ISshSession OpenShell(ConnectionRequest request);

    /// <summary>
    /// The SFTP pane's own connection, with the same prompts, stages and failures. A busy terminal cannot stall it, and
    /// it does not end with a tab.
    /// </summary>
    ISftpConnection OpenSftp(ConnectionRequest request);
}

/// <summary>Members are safe to use from any thread. Disposing disconnects.</summary>
public interface ISshConnection : IAsyncDisposable
{
    SessionStage Stage { get; }

    /// <summary>What happened so far, for "Show logs". Holds no secret.</summary>
    IReadOnlyList<string> LogLines { get; }

    /// <summary>Every stage so far, then each new one. Ends after the final stage.</summary>
    IAsyncEnumerable<SessionStage> ReadStagesAsync(CancellationToken cancellationToken = default);

    /// <summary>Every line so far, then each new one. Ends after the final stage.</summary>
    IAsyncEnumerable<string> ReadLogAsync(CancellationToken cancellationToken = default);

    /// <summary>Waits for <see cref="SessionStage.Ready"/> or a final stage, and returns it.</summary>
    Task<SessionStage> WaitUntilReadyAsync(CancellationToken cancellationToken = default);

    /// <summary>Ends the connection and waits until it is gone. Before the shell opens this cancels the attempt.</summary>
    Task DisconnectAsync();
}

/// <summary>Bytes to and from a terminal.</summary>
public interface ITerminalChannel
{
    /// <summary>
    /// The output, up to 64 KB at a time. One reader only. A slow reader slows the server down instead of filling memory.
    /// Ends when the shell ended and everything was read.
    /// </summary>
    IAsyncEnumerable<ReadOnlyMemory<byte>> ReadOutputAsync(CancellationToken cancellationToken = default);

    /// <summary>Queues input and returns at once. Ignored when the shell is not open.</summary>
    void Write(ReadOnlySpan<byte> data);

    /// <summary>Queues a size change. Before the shell opens it replaces the requested size.</summary>
    void Resize(int columns, int rows);
}

/// <summary>A shell in a terminal.</summary>
public interface ISshSession : ISshConnection, ITerminalChannel;

/// <summary>A connection that carries SFTP. The CoperaSSH.Sftp library opens a session on it.</summary>
public interface ISftpConnection : ISshConnection;
