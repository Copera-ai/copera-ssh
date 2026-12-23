using CoperaSSH.Core;

namespace CoperaSSH.Ssh.Tests.Live;

/// <summary>Servers that behave unusually or badly. Each test has its own <see cref="ScriptedServer"/>.</summary>
[Collection(nameof(LiveServers))]
public sealed class ServerBehaviourTests : IDisposable
{
    private readonly ScriptedServer _server = new(port: 0);
    private readonly SshTransport _transport = new(new InMemoryKnownHostsStore());

    public void Dispose()
    {
        _transport.DisposeAsync().AsTask().Wait(TimeSpan.FromSeconds(10));
        _server.Dispose();
    }

    [LiveFact]
    public async Task A_server_that_asks_for_nothing_connects()
    {
        var session = _transport.OpenShell(LiveServers.Fake("none", new FakePrompts(), _server.Port));

        var stage = await session.WaitUntilReadyAsync().WaitAsync(TimeSpan.FromSeconds(10));

        Assert.True(stage is SessionStage.Ready, $"{stage}");
        await session.DisconnectAsync();
        Assert.Equal(new SessionStage.Closed(null), session.Stage);
    }

    [LiveFact]
    public async Task A_refused_stored_password_is_not_sent_again()
    {
        var prompts = new FakePrompts { Answers = new(["a", "b", "c", "d", "e"]) };
        var request = LiveServers.Fake("both", prompts, _server.Port) with { Password = "stored" };

        var stage = await _transport.OpenShell(request).WaitUntilReadyAsync().WaitAsync(TimeSpan.FromSeconds(10));

        Assert.IsType<SshFailure.AuthFailed>(stage.Failure);
        Assert.Equal(
            ["interactive stored", "interactive a", "interactive b", "password c", "password d", "password e"], _server.Passwords);
        Assert.All(prompts.Asked, prompt => Assert.True(prompt.IsRetry));
    }

    [LiveTheory]
    [InlineData("hangup")]
    [InlineData("hangup-kbd")]
    public async Task A_question_is_withdrawn_when_the_server_hangs_up(string user)
    {
        var prompts = new WatchingPrompts();
        var session = _transport.OpenShell(LiveServers.Fake(user, new FakePrompts(), _server.Port) with { Prompts = prompts });

        var stage = await session.WaitUntilReadyAsync().WaitAsync(TimeSpan.FromSeconds(10));

        await prompts.Withdrawn.Task.WaitAsync(TimeSpan.FromSeconds(2));
        Assert.IsType<SshFailure.ClosedByRemote>(stage.Failure);
    }

    /// <summary>
    /// SSH.NET runs the question on a thread of its own. Its late end used to hit a disposed object there, which ended the whole
    /// app: when this breaks, the test process crashes.
    /// </summary>
    [LiveFact]
    public async Task Withdrawing_many_questions_does_not_crash()
    {
        await Task.WhenAll(Enumerable.Range(0, 40).Select(async index =>
        {
            var session = _transport.OpenShell(LiveServers.Fake("hangup-kbd", new FakePrompts { Hangs = true }, _server.Port));
            if (index % 2 == 0)
            {
                await Task.Delay(1000);
                await session.DisconnectAsync();
            }

            Assert.True((await session.WaitUntilReadyAsync().WaitAsync(TimeSpan.FromSeconds(20))).IsFinal);
        }));
        await Task.Delay(500);
    }

    /// <summary>Each open question blocks two threads. This took 13 seconds with the pool as .NET starts it on four cores.</summary>
    [LiveFact]
    public async Task Eight_questions_at_once_are_all_shown_soon()
    {
        var prompts = Enumerable.Range(0, 8).Select(_ => new FakePrompts { Hangs = true }).ToArray();
        var sessions = prompts.Select(each => _transport.OpenShell(LiveServers.Fake("kbd", each, _server.Port))).ToArray();

        await Task.WhenAll(prompts.Select(each => each.FirstQuestion.Task)).WaitAsync(TimeSpan.FromSeconds(4));

        await Task.WhenAll(sessions.Select(session => session.DisconnectAsync()));
    }

    [LiveFact]
    public async Task A_flood_of_messages_does_not_grow_the_log()
    {
        var prompts = new FakePrompts { Hangs = true };
        var session = _transport.OpenShell(LiveServers.Fake("flood", prompts, _server.Port));

        await prompts.FirstQuestion.Task.WaitAsync(TimeSpan.FromSeconds(30));

        Assert.InRange(session.LogLines.Count, Connector.MaxBanners, Connector.MaxBanners + 20);
        Assert.Single(session.LogLines, line => line.Contains("not shown", StringComparison.Ordinal));
    }

    private sealed class WatchingPrompts : IPromptResponder
    {
        internal TaskCompletionSource Withdrawn { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public async Task<string?> RespondAsync(AuthPrompt prompt, CancellationToken cancellationToken)
        {
            await using var registration = cancellationToken.Register(() => Withdrawn.TrySetResult());
            await Task.Delay(Timeout.Infinite, cancellationToken);
            return null;
        }

        public Task<HostKeyDecision> ConfirmHostKeyAsync(UnknownHostKey key, CancellationToken cancellationToken) =>
            Task.FromResult(HostKeyDecision.TrustOnce);
    }
}
