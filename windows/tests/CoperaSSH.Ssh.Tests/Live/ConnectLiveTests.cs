using System.Diagnostics;

namespace CoperaSSH.Ssh.Tests.Live;

[Collection(nameof(LiveServers))]
public sealed class ConnectLiveTests : IDisposable
{
    private readonly InMemoryKnownHostsStore _knownHosts = new();
    private readonly SshTransport _transport;

    public ConnectLiveTests() => _transport = new SshTransport(_knownHosts);

    public void Dispose() => _transport.DisposeAsync().AsTask().Wait(TimeSpan.FromSeconds(10));

    [LiveTheory]
    [InlineData("ed25519")]
    [InlineData("ecdsa256")]
    [InlineData("ecdsa384")]
    [InlineData("ecdsa521")]
    [InlineData("rsa")]
    public async Task Every_key_type_signs_in(string key) => await ReadyAsync(LiveServers.Real(key));

    [LiveTheory]
    [InlineData("ed25519_enc")]
    [InlineData("rsa_enc")]
    public async Task The_stored_passphrase_unlocks_a_key_without_a_question(string key)
    {
        var prompts = new FakePrompts();

        await ReadyAsync(LiveServers.Real(prompts: prompts) with { Identity = LiveServers.Identity(key, LiveServers.Passphrase) });

        Assert.Empty(prompts.Asked);
    }

    [LiveFact]
    public async Task A_wrong_stored_passphrase_leads_to_questions()
    {
        var prompts = new FakePrompts { Answers = new(["wrong", LiveServers.Passphrase]) };

        await ReadyAsync(LiveServers.Real(prompts: prompts) with { Identity = LiveServers.Identity("ed25519_enc", "wrong too") });

        Assert.Equal([false, true], prompts.Asked.Select(prompt => Assert.IsType<AuthPrompt.Passphrase>(prompt).IsRetry));
    }

    [LiveFact]
    public async Task Three_wrong_passphrases_end_the_attempt_before_the_network()
    {
        var prompts = new FakePrompts { Answers = new(["a", "b", "c", "d"]) };
        var session = _transport.OpenShell(
            LiveServers.Real(prompts: prompts) with { Identity = LiveServers.Identity("ed25519_enc") });

        Assert.IsType<SshFailure.Setup>((await session.WaitUntilReadyAsync()).Failure);
        Assert.Equal(3, prompts.Asked.Count);
        Assert.DoesNotContain(session.LogLines, line => line.StartsWith("Connecting", StringComparison.Ordinal));
    }

    [LiveFact]
    public async Task An_unknown_key_is_shown_saved_and_then_trusted()
    {
        var prompts = new FakePrompts { HostKey = HostKeyDecision.TrustAndSave };

        var session = await ReadyAsync(LiveServers.Real(prompts: prompts));
        await ReadyAsync(LiveServers.Real(prompts: prompts));

        var asked = Assert.Single(prompts.HostKeys);
        Assert.Contains(asked.Fingerprint, LiveServers.ReadFile("host.fingerprint"), StringComparison.Ordinal);
        Assert.Equal(("[127.0.0.1]:8122", "ED25519"), (asked.Host, asked.KeyType));
        Assert.Equal("ssh-ed25519", Assert.Single(_knownHosts.Entries).KeyType);
        Assert.Contains(session.LogLines, line => line.Contains(asked.Fingerprint, StringComparison.Ordinal));
    }

    [LiveFact]
    public async Task Thinking_longer_than_the_connect_timeout_is_fine()
    {
        var prompts = new FakePrompts { HostKeyDelay = TimeSpan.FromSeconds(3) };

        await ReadyAsync(LiveServers.Real(prompts: prompts) with { ConnectTimeout = TimeSpan.FromSeconds(2) });

        Assert.Empty(_knownHosts.Entries);
    }

    [LiveFact]
    public async Task A_rejected_key_ends_the_attempt()
    {
        var failure = await FailureAsync(LiveServers.Real(prompts: new FakePrompts { HostKey = HostKeyDecision.Reject }));

        Assert.IsType<SshFailure.HostKeyRejected>(failure);
        Assert.Empty(_knownHosts.Entries);
    }

    [LiveFact]
    public async Task A_changed_key_blocks_without_a_question()
    {
        // Of both types, as the servers differ in the one they have.
        foreach (var type in new[] { "ssh-ed25519", "ecdsa-sha2-nistp256" })
        {
            await _knownHosts.SaveAsync(
                new(LiveServers.Host, LiveServers.OtherHostKey, type, Convert.ToBase64String(HostKeysTests.Blob(type, 7))), default);
        }

        var prompts = new FakePrompts { Answers = new([LiveServers.Password]) };

        var failure = await FailureAsync(LiveServers.Fake("pw", prompts, LiveServers.OtherHostKey));

        var change = Assert.IsType<SshFailure.HostKeyChanged>(failure).Change;
        Assert.Contains(change.StoredEntry, _knownHosts.Entries);
        Assert.Equal(change.StoredEntry!.Fingerprint, change.ExpectedFingerprint);
        Assert.NotEqual(change.ExpectedFingerprint, change.PresentedFingerprint);
        Assert.Empty(prompts.HostKeys);
        Assert.Empty(prompts.Asked);
    }

    [LiveFact]
    public async Task The_stored_key_type_is_asked_for()
    {
        // The server has an Ed25519 and an ECDSA key. Knowing only the ECDSA one must not look like a new host.
        var prompts = new FakePrompts { HostKey = HostKeyDecision.TrustAndSave, Answers = new([LiveServers.Password]) };
        await ReadyAsync(LiveServers.Fake("pw", prompts) with { Password = LiveServers.Password });
        var type = Assert.Single(_knownHosts.Entries).KeyType;

        await ReadyAsync(LiveServers.Fake("pw", prompts) with { Password = LiveServers.Password });

        Assert.Single(prompts.HostKeys);
        Assert.Contains(type, new[] { "ssh-ed25519", "ecdsa-sha2-nistp256" });
    }

    [LiveFact]
    public async Task The_stored_password_is_used_once_then_the_user_is_asked()
    {
        var prompts = new FakePrompts { Answers = new(["wrong again", LiveServers.Password]) };

        await ReadyAsync(LiveServers.Fake("pw", prompts) with { Password = "wrong" });

        Assert.Equal([true, true], prompts.Asked.Select(prompt => Assert.IsType<AuthPrompt.Password>(prompt).IsRetry));
    }

    [LiveFact]
    public async Task The_failure_lists_what_the_server_accepts()
    {
        var failure = await FailureAsync(
            LiveServers.Fake("multi", new FakePrompts { Answers = new(["a", "b", "c", "d"]) }));

        Assert.Equal(["password", "publickey"], Assert.IsType<SshFailure.AuthFailed>(failure).Methods.Order());
    }

    [LiveTheory]
    [InlineData("kbd")]
    [InlineData("kbd2")]
    public async Task The_stored_password_answers_its_question_and_the_code_is_asked(string user)
    {
        var prompts = new FakePrompts { Answers = new([LiveServers.Code]) };

        await ReadyAsync(LiveServers.Fake(user, prompts) with { Password = LiveServers.Password });

        var asked = Assert.IsType<AuthPrompt.KeyboardInteractive>(Assert.Single(prompts.Asked));
        Assert.Equal(("Verification code:", false, user == "kbd"), (asked.Text, asked.IsRetry, asked.Echo));
    }

    [LiveFact]
    public async Task Closing_a_question_cancels() =>
        Assert.IsType<SshFailure.Cancelled>(await FailureAsync(LiveServers.Fake("pw", new FakePrompts())));

    [LiveTheory]
    [InlineData("pw")]
    [InlineData("kbd")]
    public async Task Disconnecting_ends_an_open_question(string user)
    {
        var prompts = new FakePrompts { Hangs = true };
        var session = _transport.OpenShell(LiveServers.Fake(user, prompts));
        await prompts.FirstQuestion.Task.WaitAsync(TimeSpan.FromSeconds(10));

        await session.DisconnectAsync().WaitAsync(TimeSpan.FromSeconds(3));

        Assert.IsType<SshFailure.Cancelled>(session.Stage.Failure);
    }

    [LiveFact]
    public async Task An_old_server_needs_the_legacy_toggle()
    {
        var request = LiveServers.Fake("pw", new FakePrompts(), LiveServers.LegacyOnly) with { Password = LiveServers.Password };

        var failure = Assert.IsType<SshFailure.Negotiation>(await FailureAsync(request));
        Assert.Equal(["diffie-hellman-group14-sha1"], failure.Offer.Where(name => name.StartsWith("diffie", StringComparison.Ordinal)));

        await ReadyAsync(request with { LegacyAlgorithms = true });
    }

    [LiveFact]
    public async Task A_silent_server_times_out()
    {
        var clock = Stopwatch.StartNew();

        var failure = await FailureAsync(
            LiveServers.Fake("pw", new FakePrompts(), LiveServers.Silent) with { ConnectTimeout = TimeSpan.FromSeconds(1) });

        Assert.IsType<SshFailure.Timeout>(failure);
        Assert.InRange(clock.Elapsed.TotalSeconds, 0.9, 3);
    }

    [LiveFact]
    public async Task Disconnecting_ends_an_attempt_at_a_silent_server()
    {
        var session = _transport.OpenShell(LiveServers.Fake("pw", new FakePrompts(), LiveServers.Silent));
        await UiThread.Until(() => session.Stage is SessionStage.Connecting);
        await Task.Delay(200);

        await session.DisconnectAsync().WaitAsync(TimeSpan.FromSeconds(2));

        Assert.IsType<SshFailure.Cancelled>(session.Stage.Failure);
    }

    [LiveFact]
    public async Task A_closed_port_and_an_unknown_name_are_told_apart()
    {
        Assert.Equal(new SshFailure.Refused(LiveServers.Host, 1), await FailureAsync(LiveServers.Fake("pw", new FakePrompts(), port: 1)));
        Assert.IsType<SshFailure.Dns>(await FailureAsync(LiveServers.Fake("pw", new FakePrompts()) with { Host = "no-such-host.invalid" }));
    }

    private async Task<ISshSession> ReadyAsync(ConnectionRequest request)
    {
        var session = _transport.OpenShell(request);
        var stage = await session.WaitUntilReadyAsync().WaitAsync(TimeSpan.FromSeconds(20));
        Assert.True(stage is SessionStage.Ready, $"{stage}\n{string.Join('\n', session.LogLines)}");
        return session;
    }

    private async Task<SshFailure?> FailureAsync(ConnectionRequest request) =>
        (await _transport.OpenShell(request).WaitUntilReadyAsync().WaitAsync(TimeSpan.FromSeconds(20))).Failure;
}
