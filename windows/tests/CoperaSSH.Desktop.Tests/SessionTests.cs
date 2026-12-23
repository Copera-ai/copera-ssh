using CoperaSSH.Core;
using CoperaSSH.Keys;
using CoperaSSH.Ssh;

namespace CoperaSSH.Desktop.Tests;

public sealed class SessionTests
{
    private static async Task<SessionModel> ConnectAsync(Bench bench, string host)
    {
        var before = bench.Transport.Sessions.Count;
        bench.Main.Connect(bench.HostNamed(host).Id);
        var session = bench.Main.Sessions.Find(bench.Main.Tabs.SelectedTab!.Id)!;
        await UiThread.Until(() => bench.Transport.Sessions.Count > before || session.NeedsUsername || session.Failure is not null);
        return session;
    }

    [Fact]
    public void A_tab_connects_with_the_settings_of_its_groups_and_closing_it_disconnects() => Bench.Run(
        async bench =>
        {
            var deploy = bench.Snapshot.Keys.Single(key => key.Label == "deploy-ed25519");
            using var generated = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519);
            await bench.AddAsync(deploy with { PrivateKey = generated.ToOpenSshText() });
            var session = await ConnectAsync(bench, "db-primary");
            var request = bench.Transport.Last.Request;
            Assert.Equal(("db-primary.example.com", 2222, "ops"), (request.Host, request.Port, request.Username));
            Assert.Equal("deploy-ed25519", request.Identity?.Label);
            Assert.True(session.ShowsConnecting);
            Assert.Equal(SessionState.Connecting, bench.Main.Tabs.SelectedTab!.State);

            bench.Transport.Last.Go(new SessionStage.Ready());
            await UiThread.Until(() => session.HadShell);
            Assert.False(session.ShowsConnecting);
            Assert.Equal(SessionState.Connected, bench.Main.Tabs.SelectedTab!.State);

            bench.Main.CloseTab(session.TabId);
            Assert.Empty(bench.Main.Sessions.All);
            Assert.True(bench.Transport.Last.IsDisconnected);
        },
        demo: true);

    [Fact]
    public void Leaving_the_shell_closes_the_tab() => Bench.Run(
        async bench =>
        {
            await ConnectAsync(bench, "nas");
            bench.Transport.Last.Go(new SessionStage.Ready());
            bench.Transport.Last.Go(new SessionStage.Closed(0));
            await UiThread.Until(() => bench.Main.Tabs.Tabs.Count == 0);
            Assert.Equal(TabSelection.Vaults, bench.Main.Tabs.Selection);
        },
        demo: true);

    [Fact]
    public void A_dropped_connection_keeps_the_terminal_and_counts_down_to_another_try() => Bench.Run(
        async bench =>
        {
            var session = await ConnectAsync(bench, "nas");
            bench.Transport.Last.Go(new SessionStage.Ready());
            bench.Transport.Last.Fail(new SshFailure.KeepaliveTimeout());
            await UiThread.Until(() => session.ReconnectCountdown is not null);
            Assert.True(session.ShowsDisconnected);
            Assert.False(session.ShowsConnecting);
            Assert.Equal(SessionState.Disconnected, bench.Main.Tabs.SelectedTab!.State);

            session.HideDisconnected();
            Assert.False(session.ShowsDisconnected);
            Assert.Null(session.ReconnectCountdown);

            var question = bench.Transport.Last.Request.Prompts.ConfirmHostKeyAsync(new UnknownHostKey("nas", "ED25519", "SHA256:x"), CancellationToken.None);
            await UiThread.Until(() => session.AskedHostKey);
            session.Prompts.Decide(HostKeyDecision.TrustOnce);
            await question;
            await UiThread.Until(() => session.Prompts.Pending is null);

            session.Reconnect();
            Assert.False(session.AskedHostKey);
            Assert.Equal(2, bench.Transport.Sessions.Count);
            Assert.True(session.IsReconnecting);
            Assert.True(session.ShowsDisconnected);
            bench.Transport.Last.Go(new SessionStage.Ready());
            await UiThread.Until(() => session.Stage is SessionStage.Ready);
            Assert.False(session.ShowsDisconnected);
        },
        demo: true);

    [Fact]
    public void A_missing_user_name_is_asked_for_and_saved_only_on_request() => Bench.Run(async bench =>
    {
        await bench.AddAsync(new Host { VaultId = bench.Vault, Address = "app.example.com" });
        var session = await ConnectAsync(bench, "app.example.com");
        Assert.True(session.NeedsUsername);
        Assert.Empty(bench.Transport.Sessions);
        Assert.Equal(TrackState.Waiting, session.Track.Nodes[0].State);

        await session.ProvideUsernameAsync(" sam ", save: false);
        Assert.Equal("sam", bench.Transport.Last.Request.Username);
        Assert.Null(bench.HostNamed("app.example.com").Username);

        await session.StartAsync();
        Assert.True(session.NeedsUsername);
        await session.ProvideUsernameAsync("sam", save: true);
        await UiThread.Until(() => bench.HostNamed("app.example.com").Username == "sam");
    });

    [Fact]
    public void A_quick_connection_remembers_the_name_typed_for_it() => Bench.Run(async bench =>
    {
        Assert.True(bench.Main.QuickConnect("app.example.com"));
        var session = bench.Main.Sessions.All.Single();
        await UiThread.Until(() => session.NeedsUsername);
        await session.ProvideUsernameAsync("sam", save: false);
        bench.Transport.Last.Fail(new SshFailure.Refused("app.example.com", 22));
        await UiThread.Until(() => session.Failure is not null);
        Assert.Equal("Connection refused", session.Failure!.Title);
        await session.StartAsync();
        Assert.False(session.NeedsUsername);
        Assert.Equal("sam", bench.Transport.Last.Request.Username);
    });

    [Fact]
    public void A_password_is_saved_once_the_server_accepted_it() => Bench.Run(
        async bench =>
        {
            var session = await ConnectAsync(bench, "pi-hole");
            var prompts = bench.Transport.Last.Request.Prompts;
            var first = Task.Run(() => prompts.RespondAsync(new AuthPrompt.Password("pi", "pi-hole"), CancellationToken.None));
            await UiThread.Until(() => session.Prompts.Pending is not null);
            session.Answer("wrong", savePassword: true);
            Assert.Equal("wrong", await first);

            var second = Task.Run(() => prompts.RespondAsync(new AuthPrompt.Password("pi", "pi-hole") { IsRetry = true }, CancellationToken.None));
            await UiThread.Until(() => session.Prompts.Pending is PromptBroker.SecretQuestion { Prompt.IsRetry: true });
            session.Answer("right", savePassword: true);
            Assert.Equal("right", await second);
            Assert.Null(bench.HostNamed("pi-hole").Password);

            bench.Transport.Last.Go(new SessionStage.Ready());
            await UiThread.Until(() => bench.HostNamed("pi-hole").Password == "right");
        },
        demo: true);

    [Fact]
    public void Questions_wait_their_turn_and_leave_when_the_connection_stops_waiting() => Bench.Run(async bench =>
    {
        var broker = new PromptBroker();
        IPromptResponder responder = broker;
        using var cancellation = new CancellationTokenSource();
        var hostKey = responder.ConfirmHostKeyAsync(new UnknownHostKey("a", "ED25519", "SHA256:x"), cancellation.Token);
        var password = responder.RespondAsync(new AuthPrompt.Password("sam", "a"), CancellationToken.None);
        await UiThread.Until(() => broker.Pending is PromptBroker.HostKeyQuestion);
        await cancellation.CancelAsync();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => hostKey);
        await UiThread.Until(() => broker.Pending is PromptBroker.SecretQuestion);
        broker.CancelAll();
        Assert.Null(await password);
        await UiThread.Until(() => broker.Pending is null);
    });

    [Fact]
    public void A_trusted_key_goes_to_the_vault_of_the_host_and_counts_in_every_vault() => Bench.Run(
        async bench =>
        {
            var shared = bench.Main.OtherVaults.Single();
            await bench.Main.SwitchVaultAsync(shared.Id);
            var host = bench.Snapshot.Hosts.First();
            await ConnectAsync(bench, host.DisplayName);
            await bench.Main.SwitchVaultAsync(bench.Main.OtherVaults.Single().Id);

            var store = bench.Transport.KnownHosts;
            var port = bench.Transport.Last.Request.Port;
            var entry = new KnownHostEntry(host.Address, port, "ssh-ed25519", "AAAA");
            await store.SaveAsync(entry, CancellationToken.None);
            await store.SaveAsync(entry, CancellationToken.None);
            Assert.Single((await bench.Vaults.GetSnapshotAsync(shared.Id)).KnownHosts, item => item.PublicKey == "AAAA");
            Assert.Equal(entry, Assert.Single(await store.FindAsync(host.Address.ToUpperInvariant(), port, CancellationToken.None)));

            await store.SaveAsync(new KnownHostEntry("quick.example.com", 22, "ssh-ed25519", "BBBB"), CancellationToken.None);
            await UiThread.Until(() => bench.Snapshot.KnownHosts.Any(item => item.PublicKey == "BBBB"));
            await store.RemoveAsync(host.Address, port, "ssh-ed25519", CancellationToken.None);
            Assert.Empty(await store.FindAsync(host.Address, port, CancellationToken.None));
        },
        demo: true);

    [Fact]
    public void A_changed_host_key_blocks_until_it_is_replaced() => Bench.Run(
        async bench =>
        {
            var session = await ConnectAsync(bench, "nas");
            var request = bench.Transport.Last.Request;
            var stored = new KnownHostEntry(request.Host, request.Port, "ssh-ed25519", "AAAA");
            await bench.Transport.KnownHosts.SaveAsync(stored, CancellationToken.None);
            bench.Transport.Last.Fail(new SshFailure.HostKeyChanged(new HostKeyChange("nas", "ED25519", "SHA256:a", "SHA256:b", stored)));
            await UiThread.Until(() => session.HostKeyChange is not null);
            Assert.True(session.ShowsConnecting);
            Assert.True(session.Track.IsFailed);
            await bench.Main.SwitchVaultAsync(bench.Main.OtherVaults.Single().Id);
            await bench.Main.EditHostAsync((SessionTarget.SavedHost)session.Target);
            Assert.Equal(bench.HostNamed("nas").Id, bench.Main.Panel?.ItemId);
            Assert.Null(session.ReconnectCountdown);

            await session.ReplaceHostKeyAsync();
            Assert.Equal(2, bench.Transport.Sessions.Count);
            Assert.Empty(await bench.Transport.KnownHosts.FindAsync(request.Host, request.Port, CancellationToken.None));
        },
        demo: true);

    [Fact]
    public void Legacy_algorithms_are_remembered_for_the_host() => Bench.Run(
        async bench =>
        {
            var session = await ConnectAsync(bench, "nas");
            bench.Transport.Last.Fail(new SshFailure.Negotiation("cipher", ["aes128-cbc"]));
            await UiThread.Until(() => session.OffersLegacyAlgorithms);
            session.EnableLegacyAlgorithms();
            Assert.True(bench.Transport.Last.Request.LegacyAlgorithms);
            await UiThread.Until(() => ConnectionPlan.ForHost(bench.HostNamed("nas"), bench.Snapshot).LegacyAlgorithms);
        },
        demo: true);

    [Fact]
    public void Start_over_uses_the_host_as_it_is_now_and_a_removed_one_says_so() => Bench.Run(
        async bench =>
        {
            var session = await ConnectAsync(bench, "nas");
            bench.Main.OpenDetails(bench.HostNamed("nas").Id);
            ((HostDetailsModel)bench.Main.Panel!).Address = "192.0.2.99";
            await session.StartAsync();
            Assert.Equal("192.0.2.99", bench.Transport.Last.Request.Host);
            Assert.True(bench.Transport.Sessions[0].IsDisconnected);

            await bench.Main.Store.RemoveAsync([bench.HostNamed("nas").Id]);
            await session.StartAsync();
            Assert.Equal("This host is no longer in the vault.", session.Failure?.Detail);
            Assert.Equal(SessionState.Failed, bench.Main.Tabs.SelectedTab!.State);
        },
        demo: true);

    [Fact]
    public void The_terminal_follows_the_theme_of_the_host_and_the_settings() => Bench.Run(
        async bench =>
        {
            var session = await ConnectAsync(bench, "nas");
            Assert.Equal("Nord", session.Appearance.Theme.Name);
            bench.Settings.Update(settings => settings with { Terminal = settings.Terminal with { FontSize = 20 } });
            Assert.Equal(("Nord", 20), (session.Appearance.Theme.Name, session.Appearance.FontSize));
            await bench.Main.SwitchVaultAsync(bench.Main.OtherVaults.Single().Id);
            Assert.Equal("Nord", session.Appearance.Theme.Name);
        },
        demo: true);

    [Fact]
    public void The_new_tab_page_finds_hosts_tabs_and_addresses() => Bench.Run(
        async bench =>
        {
            await ConnectAsync(bench, "bastion");
            var page = new NewTabModel(bench.Main, bench.Main.Tabs.OpenNewTabPage());
            Assert.Equal(["bastion"], page.Sections.Single().Rows.Select(row => row.Title));

            page.Query = "bas";
            Assert.Equal(["Hosts", "Tabs", "Quick connect"], page.Sections.Select(section => section.Title));
            page.Query = "sam@bastion.example.com";
            Assert.Equal("Quick connect", page.Sections[0].Title);
            page.Submit();
            Assert.Equal(2, bench.Main.Tabs.Tabs.Count);
            Assert.False(bench.Main.Tabs.SelectedTab!.IsNewTabPage);
            Assert.Equal(2, bench.Main.Sessions.All.Count);
        },
        demo: true);

    [Fact]
    public void The_track_shows_the_host_key_only_when_it_was_asked()
    {
        var known = ConnectionTrack.For(new SessionStage.Authenticating("password"), asksHostKey: false, waits: false);
        Assert.Equal([TrackState.Active, TrackState.Pending], known.Nodes.Select(node => node.State));
        var asked = ConnectionTrack.For(new SessionStage.HostKey("ED25519", "SHA256:x"), asksHostKey: true, waits: true);
        Assert.Equal([TrackState.Done, TrackState.Waiting, TrackState.Pending], asked.Nodes.Select(node => node.State));
        Assert.Equal(0.5, asked.Fill);
        Assert.Equal(1, ConnectionTrack.For(new SessionStage.Ready(), asksHostKey: false, waits: false).Fill);
    }
}
