namespace CoperaSSH.Ssh;

/// <summary>Connections through SSH.NET. Uses nothing of the user's <c>~/.ssh</c>.</summary>
public sealed class SshTransport : ISshTransport
{
    /// <summary>
    /// SSH.NET blocks two threads of the pool while a question is open. The pool starts with one per core and then adds
    /// about one a second, so a few questions at once would hold up each other and the app. Enough for 40 of them;
    /// threads are only created when needed.
    /// </summary>
    internal const int MinThreads = 100;

    private readonly IKnownHostsStore _knownHosts;
    private readonly Lock _lock = new();
    private readonly HashSet<SshConnection> _connections = [];
    private bool _disposed;

    public SshTransport(IKnownHostsStore knownHosts)
    {
        _knownHosts = knownHosts;
        ThreadPool.GetMinThreads(out var workers, out var ports);
        if (workers < MinThreads)
        {
            ThreadPool.SetMinThreads(MinThreads, ports);
        }
    }

    public ISshSession OpenShell(ConnectionRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);
        return Start(new ShellSession(request, _knownHosts));
    }

    public ISftpConnection OpenSftp(ConnectionRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);
        return Start(new SftpConnection(request, _knownHosts));
    }

    public async ValueTask DisposeAsync()
    {
        SshConnection[] open;
        lock (_lock)
        {
            _disposed = true;
            open = [.. _connections];
        }

        await Task.WhenAll(open.Select(connection => connection.DisconnectAsync())).ConfigureAwait(false);
    }

    private T Start<T>(T connection)
        where T : SshConnection
    {
        lock (_lock)
        {
            ObjectDisposedException.ThrowIf(_disposed, this);
            _connections.Add(connection);
            connection.Start();
        }

        _ = connection.Finished.ContinueWith(_ => Forget(connection), TaskScheduler.Default);
        return connection;
    }

    private void Forget(SshConnection connection)
    {
        lock (_lock)
        {
            _connections.Remove(connection);
        }
    }
}
