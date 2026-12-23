namespace CoperaSSH.Ssh.Tests;

public sealed class ConnectionControllerTests : IDisposable
{
    private static readonly ReconnectPolicy Quick = new() { InitialDelay = TimeSpan.FromMilliseconds(20), MaxAttempts = 2 };

    private readonly FakeTransport _transport = new();
    private readonly InMemoryKnownHostsStore _knownHosts = new();

    private FakeSession Last => _transport.Sessions[^1];

    public void Dispose() => _transport.DisposeAsync().AsTask().Wait(TimeSpan.FromSeconds(10));

    [Fact]
    public void It_shows_the_stages_and_the_log_of_its_session() => UiThread.Run(async () =>
    {
        var controller = Create();
        ISshSession? started = null;
        controller.SessionStarted += session => started = session;

        controller.Connect();
        Last.Log("one");
        Last.Log("two");
        Last.Move(new SessionStage.Ready());

        await UiThread.Until(() => controller.Stage is SessionStage.Ready && controller.LogLines.Count == 2);
        Assert.Same(Last, started);
        Assert.Equal(["one", "two"], controller.LogLines);
    });

    [Fact]
    public void A_dropped_connection_comes_back_until_the_attempts_run_out() => UiThread.Run(async () =>
    {
        var controller = Create();
        controller.Connect();
        Last.Fail(new SshFailure.ClosedByRemote());
        await UiThread.Until(() => _transport.Sessions.Count == 2);
        Assert.Equal((1, null), (controller.Attempt, controller.ReconnectCountdown));

        Last.Fail(new SshFailure.Timeout());
        await UiThread.Until(() => _transport.Sessions.Count == 3);
        Last.Fail(new SshFailure.Timeout());
        await Task.Delay(150);

        Assert.Equal(3, _transport.Sessions.Count);
        Assert.IsType<SshFailure.Timeout>(controller.Stage!.Failure);
        controller.Reconnect();
        Assert.Equal((4, 0), (_transport.Sessions.Count, controller.Attempt));
    });

    [Fact]
    public void Signing_in_starts_the_attempts_over() => UiThread.Run(async () =>
    {
        var controller = Create();
        controller.Connect();
        Last.Fail(new SshFailure.ClosedByRemote());
        await UiThread.Until(() => _transport.Sessions.Count == 2);

        Last.Move(new SessionStage.Authenticated());

        await UiThread.Until(() => controller.Attempt == 0);
    });

    [Fact]
    public void Decisions_and_normal_ends_do_not_reconnect() => UiThread.Run(async () =>
    {
        foreach (var final in new SessionStage[]
        {
            new SessionStage.Failed(new SshFailure.AuthFailed([])), new SessionStage.Failed(new SshFailure.Cancelled()),
            new SessionStage.Closed(0),
        })
        {
            var controller = Create();
            controller.Connect();
            var count = _transport.Sessions.Count;
            Last.Move(final);
            await UiThread.Until(() => controller.Stage == final);
            await Task.Delay(60);
            Assert.Equal(count, _transport.Sessions.Count);
        }
    });

    [Fact]
    public void Cancelling_or_closing_stops_the_countdown() => UiThread.Run(async () =>
    {
        foreach (var stop in new Func<ConnectionController, Task>[]
        {
            controller => { controller.CancelReconnect(); return Task.CompletedTask; },
            controller => controller.DisconnectAsync(),
        })
        {
            var controller = Create(Quick with { InitialDelay = TimeSpan.FromMilliseconds(100) });
            controller.Connect();
            var count = _transport.Sessions.Count;
            Last.Fail(new SshFailure.ClosedByRemote());
            await UiThread.Until(() => controller.ReconnectCountdown == 1);

            await stop(controller);
            await Task.Delay(200);

            Assert.Null(controller.ReconnectCountdown);
            Assert.Equal(count, _transport.Sessions.Count);
        }
    });

    [Fact]
    public void Closing_right_after_the_connection_dropped_stays_closed() => UiThread.Run(async () =>
    {
        var controller = Create();
        controller.Connect();
        Last.Move(new SessionStage.Ready());
        await UiThread.Until(() => controller.Stage is SessionStage.Ready);

        Last.Fail(new SshFailure.KeepaliveTimeout()); // not handled yet when the next line runs
        await controller.DisconnectAsync();
        await Task.Delay(100);

        Assert.Single(_transport.Sessions);
        controller.Connect();
        Last.Fail(new SshFailure.ClosedByRemote());
        await UiThread.Until(() => _transport.Sessions.Count == 3); // a new start reconnects as before
    });

    [Fact]
    public void A_new_connection_ends_the_old_one_and_ignores_it() => UiThread.Run(async () =>
    {
        var controller = Create();
        controller.Connect();
        var first = Last;
        controller.Connect();
        Last.Move(new SessionStage.Ready());

        await UiThread.Until(() => controller.Stage is SessionStage.Ready);
        Assert.True(first.IsDisconnected);
        Assert.Same(Last, controller.Session);
    });

    [Fact]
    public void The_legacy_button_changes_the_request_and_connects() => UiThread.Run(() =>
    {
        var controller = Create();
        var saved = 0;
        controller.LegacyAlgorithmsEnabled += () => saved++;
        controller.Connect();
        Last.Fail(new SshFailure.Negotiation("key exchange algorithm", ["x"]));

        controller.EnableLegacyAlgorithmsAndRetry();

        Assert.True(Last.Request.LegacyAlgorithms);
        Assert.Equal((1, 2), (saved, _transport.Sessions.Count));
        return Task.CompletedTask;
    });

    [Fact]
    public void Replacing_a_changed_key_forgets_only_that_key() => UiThread.Run(async () =>
    {
        var stored = new KnownHostEntry("server.example", 22, "ssh-ed25519", "AAAA");
        var other = stored with { KeyType = "ssh-rsa" };
        await _knownHosts.SaveAsync(stored, default);
        await _knownHosts.SaveAsync(other, default);
        var controller = Create();
        controller.Connect();
        Last.Fail(new SshFailure.HostKeyChanged(new HostKeyChange("server.example", "ED25519", "a", "b", stored)));
        await UiThread.Until(() => controller.Stage?.Failure is not null);

        await controller.ReplaceHostKeyAndReconnectAsync();

        Assert.Equal([other], _knownHosts.Entries);
        Assert.Equal(2, _transport.Sessions.Count);
    });

    private ConnectionController Create(ReconnectPolicy? policy = null) =>
        new(_transport, Requests.To(), _knownHosts, policy ?? Quick);
}
