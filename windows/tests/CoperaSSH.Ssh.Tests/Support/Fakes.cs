using System.Runtime.CompilerServices;

namespace CoperaSSH.Ssh.Tests;

/// <summary>Answers from queues and records what was asked.</summary>
internal sealed class FakePrompts : IPromptResponder
{
    private readonly Lock _lock = new();

    internal HostKeyDecision HostKey { get; init; } = HostKeyDecision.TrustOnce;

    internal TimeSpan HostKeyDelay { get; init; }

    /// <summary>An empty queue answers <c>null</c>: the user cancelled.</summary>
    internal Queue<string> Answers { get; init; } = new();

    /// <summary>Never answers, so a test can cancel while the question is open.</summary>
    internal bool Hangs { get; init; }

    internal List<AuthPrompt> Asked { get; } = [];

    internal List<UnknownHostKey> HostKeys { get; } = [];

    internal TaskCompletionSource FirstQuestion { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

    public async Task<string?> RespondAsync(AuthPrompt prompt, CancellationToken cancellationToken)
    {
        lock (_lock)
        {
            Asked.Add(prompt);
        }

        FirstQuestion.TrySetResult();
        if (Hangs)
        {
            await Task.Delay(Timeout.Infinite, cancellationToken);
        }

        lock (_lock)
        {
            return Answers.TryDequeue(out var answer) ? answer : null;
        }
    }

    public async Task<HostKeyDecision> ConfirmHostKeyAsync(UnknownHostKey key, CancellationToken cancellationToken)
    {
        HostKeys.Add(key);
        await Task.Delay(HostKeyDelay, cancellationToken);
        return HostKey;
    }
}

/// <summary>Sessions whose stages the test drives.</summary>
internal sealed class FakeTransport : ISshTransport
{
    internal List<FakeSession> Sessions { get; } = [];

    public ISshSession OpenShell(ConnectionRequest request)
    {
        var session = new FakeSession(request);
        Sessions.Add(session);
        return session;
    }

    public ISftpConnection OpenSftp(ConnectionRequest request) => throw new NotSupportedException();

    public ValueTask DisposeAsync() => ValueTask.CompletedTask;
}

internal sealed class FakeSession(ConnectionRequest request) : ISshSession
{
    private readonly History<SessionStage> _stages = new();
    private readonly History<string> _log = new();

    internal ConnectionRequest Request { get; } = request;

    internal bool IsDisconnected { get; private set; }

    public SessionStage Stage { get; private set; } = new SessionStage.Resolving();

    public IReadOnlyList<string> LogLines => _log.Items;

    public IAsyncEnumerable<SessionStage> ReadStagesAsync(CancellationToken cancellationToken = default) =>
        _stages.ReadAsync(cancellationToken);

    public IAsyncEnumerable<string> ReadLogAsync(CancellationToken cancellationToken = default) => _log.ReadAsync(cancellationToken);

    public Task<SessionStage> WaitUntilReadyAsync(CancellationToken cancellationToken = default) => Task.FromResult(Stage);

    public Task DisconnectAsync()
    {
        IsDisconnected = true;
        Move(new SessionStage.Closed(null));
        return Task.CompletedTask;
    }

    public ValueTask DisposeAsync() => new(DisconnectAsync());

    public async IAsyncEnumerable<ReadOnlyMemory<byte>> ReadOutputAsync(
        [EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        await Task.CompletedTask;
        yield break;
    }

    public void Write(ReadOnlySpan<byte> data)
    {
    }

    public void Resize(int columns, int rows)
    {
    }

    internal void Move(SessionStage stage)
    {
        Stage = stage;
        _stages.Add(stage, stage.IsFinal);
        if (stage.IsFinal)
        {
            _log.Complete();
        }
    }

    internal void Fail(SshFailure failure) => Move(new SessionStage.Failed(failure));

    internal void Log(string line) => _log.Add(line);
}

internal static class Requests
{
    internal static ConnectionRequest To(string host = "server.example", int port = 22) =>
        new() { Host = host, Port = port, Username = "user", Prompts = new FakePrompts() };
}
