using Renci.SshNet;

namespace CoperaSSH.Ssh;

/// <summary>What a shell and an SFTP connection share: stages, log, connecting and ending.</summary>
internal abstract class SshConnection(ConnectionRequest request, IKnownHostsStore knownHosts) : ISshConnection
{
    private readonly CancellationTokenSource _disconnect = new();
    private readonly History<SessionStage> _stages = new();
    private readonly History<string> _log = new();
    private readonly Lock _lock = new();
    private SessionStage _stage = new SessionStage.Resolving();
    private Task _run = Task.CompletedTask;

    public SessionStage Stage
    {
        get
        {
            lock (_lock)
            {
                return _stage;
            }
        }
    }

    public IReadOnlyList<string> LogLines => _log.Items;

    /// <summary>Completes with the connection. Never faults.</summary>
    internal Task Finished => _run;

    protected ConnectionRequest Request => request;

    /// <summary>Cancelled when the user disconnects.</summary>
    protected CancellationToken Disconnecting => _disconnect.Token;

    public IAsyncEnumerable<SessionStage> ReadStagesAsync(CancellationToken cancellationToken = default) =>
        _stages.ReadAsync(cancellationToken);

    public IAsyncEnumerable<string> ReadLogAsync(CancellationToken cancellationToken = default) => _log.ReadAsync(cancellationToken);

    public async Task<SessionStage> WaitUntilReadyAsync(CancellationToken cancellationToken = default)
    {
        await foreach (var stage in ReadStagesAsync(cancellationToken).ConfigureAwait(false))
        {
            if (stage is SessionStage.Ready || stage.IsFinal)
            {
                return stage;
            }
        }

        return Stage;
    }

    public async Task DisconnectAsync()
    {
        await _disconnect.CancelAsync().ConfigureAwait(false);
        await _run.ConfigureAwait(false);
    }

    public async ValueTask DisposeAsync()
    {
        await DisconnectAsync().ConfigureAwait(false);
        GC.SuppressFinalize(this);
    }

    internal void Start()
    {
        _stages.Add(_stage);
        _run = Task.Run(RunAsync);
    }

    protected abstract BaseClient CreateClient(ConnectionInfo info);

    /// <summary>Uses the connection until it is over, and returns the final stage.</summary>
    protected abstract Task<SessionStage> ServeAsync(Link link);

    /// <summary>Called once, after the final stage, also when the connection never came up.</summary>
    protected virtual void OnEnded()
    {
    }

    protected void Report(SessionStage stage)
    {
        lock (_lock)
        {
            // Some stages repeat: a second connection after the host key question, each authentication method.
            if (stage.Rank < _stage.Rank || _stage.IsFinal || stage == _stage)
            {
                return;
            }

            _stage = stage;
            _stages.Add(stage, stage.IsFinal);
        }
    }

    protected void Log(string line) => _log.Add(line);

    /// <summary>The end of a connection that worked: what the user asked for is not a failure.</summary>
    protected async Task<SessionStage> EndOfAsync(Link link)
    {
        var reason = await link.Ended.ConfigureAwait(false);
        return reason is null || Disconnecting.IsCancellationRequested
            ? new SessionStage.Closed(null)
            : new SessionStage.Failed(reason);
    }

    private async Task RunAsync()
    {
        SessionStage final;
        try
        {
            var connector = new Connector(request, knownHosts, CreateClient, Report, Log);
            await using var link = await connector.ConnectAsync(Disconnecting).ConfigureAwait(false);
            Report(new SessionStage.Authenticated());
            final = await ServeAsync(link).ConfigureAwait(false);
        }
        catch (SshFailureException exception)
        {
            final = new SessionStage.Failed(exception.Failure);
        }
#pragma warning disable CA1031 // Every end of a connection is a stage; nothing may be lost in this background task.
        catch (Exception exception)
#pragma warning restore CA1031
        {
            final = Disconnecting.IsCancellationRequested
                ? new SessionStage.Closed(null)
                : new SessionStage.Failed(Failures.Classify(exception, request, []));
        }

        Log(final switch
        {
            SessionStage.Failed { Reason: var reason } => reason.Description,
            SessionStage.Closed { ExitCode: { } code } => $"The shell ended with status {code}",
            _ => "Disconnected",
        });
        Report(final);
        _log.Complete();
        OnEnded();
    }
}

/// <summary>A connection for SFTP. <see cref="Client"/> is usable while the stage is <see cref="SessionStage.Ready"/>.</summary>
internal sealed class SftpConnection(ConnectionRequest request, IKnownHostsStore knownHosts)
    : SshConnection(request, knownHosts), ISftpConnection
{
    internal SftpClient? Client { get; private set; }

    /// <summary>What the server showed, in Base64.</summary>
    internal string HostKey { get; private set; } = "";

    internal (string Host, int Port) Address => (Request.Host.ToUpperInvariant(), Request.Port);

    protected override BaseClient CreateClient(ConnectionInfo info)
    {
        Client = new SftpClient(info);
        Client.HostKeyReceived += (_, received) => HostKey = Convert.ToBase64String(received.HostKey);
        return Client;
    }

    protected override async Task<SessionStage> ServeAsync(Link link)
    {
        Report(new SessionStage.Ready());
        await Task.WhenAny(link.Ended, Task.Delay(Timeout.Infinite, Disconnecting)).ConfigureAwait(false);
        if (Disconnecting.IsCancellationRequested)
        {
            return new SessionStage.Closed(null);
        }

        return await EndOfAsync(link).ConfigureAwait(false);
    }
}
