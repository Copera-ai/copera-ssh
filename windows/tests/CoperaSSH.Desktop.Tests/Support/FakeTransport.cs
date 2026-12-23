using System.Threading.Channels;
using CoperaSSH.Ssh;

namespace CoperaSSH.Desktop.Tests;

/// <summary>Connections that do what the test says.</summary>
internal sealed class FakeTransport : ISshTransport
{
    internal IKnownHostsStore KnownHosts { get; set; } = new InMemoryKnownHostsStore();

    internal List<FakeSession> Sessions { get; } = [];

    internal FakeSession Last => Sessions[^1];

    public ISshSession OpenShell(ConnectionRequest request)
    {
        var session = new FakeSession(request);
        Sessions.Add(session);
        return session;
    }

    public ISftpConnection OpenSftp(ConnectionRequest request) => (ISftpConnection)OpenShell(request);

    public ValueTask DisposeAsync() => ValueTask.CompletedTask;
}

internal sealed class FakeSession(ConnectionRequest request) : ISshSession, ISftpConnection
{
    private readonly Channel<SessionStage> _stages = Channel.CreateUnbounded<SessionStage>();
    private readonly Channel<string> _log = Channel.CreateUnbounded<string>();

    internal ConnectionRequest Request { get; } = request;

    internal bool IsDisconnected { get; private set; }

    public SessionStage Stage { get; private set; } = new SessionStage.Resolving();

    public IReadOnlyList<string> LogLines => [];

    public IAsyncEnumerable<SessionStage> ReadStagesAsync(CancellationToken cancellationToken = default) => _stages.Reader.ReadAllAsync(cancellationToken);

    public IAsyncEnumerable<string> ReadLogAsync(CancellationToken cancellationToken = default) => _log.Reader.ReadAllAsync(cancellationToken);

    public Task<SessionStage> WaitUntilReadyAsync(CancellationToken cancellationToken = default) => Task.FromResult(Stage);

    public Task DisconnectAsync()
    {
        IsDisconnected = true;
        _stages.Writer.TryComplete();
        _log.Writer.TryComplete();
        return Task.CompletedTask;
    }

    public async IAsyncEnumerable<ReadOnlyMemory<byte>> ReadOutputAsync(
        [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        await Task.Delay(Timeout.Infinite, cancellationToken);
        yield break;
    }

    public void Write(ReadOnlySpan<byte> data)
    {
    }

    public void Resize(int columns, int rows)
    {
    }

    public ValueTask DisposeAsync() => new(DisconnectAsync());

    internal void Log(string line) => _log.Writer.TryWrite(line);

    internal void Go(SessionStage stage)
    {
        Stage = stage;
        _stages.Writer.TryWrite(stage);
        if (stage.IsFinal)
        {
            _stages.Writer.TryComplete();
        }
    }

    internal void Fail(SshFailure failure) => Go(new SessionStage.Failed(failure));
}
