using System.Globalization;
using System.Text;

namespace CoperaSSH.Ssh.Tests.Live;

[Collection(nameof(LiveServers))]
public sealed class SessionLiveTests : IDisposable
{
    private readonly SshTransport _transport = new(new InMemoryKnownHostsStore());

    public void Dispose() => _transport.DisposeAsync().AsTask().Wait(TimeSpan.FromSeconds(10));

    [LiveFact]
    public async Task A_shell_starts_resizes_and_reports_its_exit_status()
    {
        var session = _transport.OpenShell(LiveServers.Real() with
        {
            StartupCommand = "echo START$((6*7))",
            Terminal = new TerminalSize(100, 30),
        });
        var output = new OutputReader(session);
        await output.Until("START42");

        session.Write("stty size\r"u8);
        await output.Until("30 100");
        session.Resize(133, 41);
        session.Write("stty size\r"u8);
        await output.Until("41 133");
        session.Write("exit 7\r"u8);
        await output.Finished.WaitAsync(TimeSpan.FromSeconds(5));

        await UiThread.Until(() => session.Stage.IsFinal);
        Assert.Equal(new SessionStage.Closed(7), session.Stage);
        Assert.Equal(
            ["Resolving", "Connecting", "HostKey", "Authenticating", "Authenticated", "Ready", "Closed"],
            await StageNamesAsync(session));
    }

    [LiveFact]
    public async Task A_size_from_before_the_shell_opens_is_used()
    {
        var session = _transport.OpenShell(LiveServers.Real());
        session.Resize(91, 17);
        var output = new OutputReader(session);
        await session.WaitUntilReadyAsync();

        session.Write("stty size\r"u8);

        await output.Until("17 91");
    }

    [LiveFact]
    public async Task Output_arrives_complete_even_when_the_reader_is_slow()
    {
        const int lines = 1_500_000;
        var session = _transport.OpenShell(LiveServers.Real() with { Keepalive = new Keepalive(TimeSpan.FromMilliseconds(300), 2) });
        await session.WaitUntilReadyAsync();
        session.Write(Encoding.ASCII.GetBytes($"stty -echo; PS1=; clear; echo BEGIN; seq -f %.0f 1 {lines}; exit\r"));
        await Task.Delay(TimeSpan.FromSeconds(3)); // longer than the keepalive allows: a paused reader is not a dead server

        var (expected, seen, tail) = (1, false, "");
        await foreach (var chunk in session.ReadOutputAsync())
        {
            var text = tail + Encoding.ASCII.GetString(chunk.Span);
            var parts = text.Split('\n');
            tail = parts[^1];
            foreach (var line in parts[..^1])
            {
                seen |= line.EndsWith("BEGIN\r", StringComparison.Ordinal);
                if (seen && int.TryParse(line.TrimEnd('\r'), NumberStyles.None, CultureInfo.InvariantCulture, out var number))
                {
                    Assert.Equal(expected++, number);
                }
            }
        }

        Assert.Equal(lines, expected - 1);
        Assert.IsType<SessionStage.Closed>(session.Stage);
    }

    [LiveFact]
    public async Task Disconnecting_is_not_a_failure_and_ends_the_output()
    {
        var session = _transport.OpenShell(LiveServers.Real());
        var output = new OutputReader(session);
        await session.WaitUntilReadyAsync();

        await session.DisconnectAsync().WaitAsync(TimeSpan.FromSeconds(3));

        await output.Finished.WaitAsync(TimeSpan.FromSeconds(3));
        Assert.Equal(new SessionStage.Closed(null), session.Stage);
    }

    [LiveFact]
    public async Task Disconnecting_works_while_nobody_reads_a_flood()
    {
        var session = _transport.OpenShell(LiveServers.Real());
        await session.WaitUntilReadyAsync();
        session.Write("yes\r"u8);
        await Task.Delay(1000);

        await session.DisconnectAsync().WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(new SessionStage.Closed(null), session.Stage);
    }

    [LiveFact]
    public async Task Closing_the_transport_ends_every_connection()
    {
        var transport = new SshTransport(new InMemoryKnownHostsStore());
        ISshConnection[] open = [transport.OpenShell(LiveServers.Real()), transport.OpenSftp(LiveServers.Real())];
        foreach (var connection in open)
        {
            Assert.IsType<SessionStage.Ready>(await connection.WaitUntilReadyAsync());
        }

        await transport.DisposeAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(5));

        Assert.All(open, connection => Assert.Equal(new SessionStage.Closed(null), connection.Stage));
    }

    [LiveFact]
    public async Task The_server_ending_the_connection_is_noticed()
    {
        var session = _transport.OpenShell(LiveServers.Real());
        await session.WaitUntilReadyAsync();

        // The parent of the shell is the server process of this connection.
        session.Write("kill -9 $PPID\r"u8);

        await UiThread.Until(() => session.Stage.IsFinal);
        Assert.IsType<SshFailure.ClosedByRemote>(session.Stage.Failure);
    }

    [LiveFact]
    public async Task A_silent_network_is_noticed_by_the_keepalive()
    {
        var freeze = LiveServers.FilePath("freeze");
        var request = LiveServers.Real(port: LiveServers.Freezable) with { Keepalive = new Keepalive(TimeSpan.FromSeconds(1), 2) };
        await using var session = _transport.OpenShell(request);
        await session.WaitUntilReadyAsync();
        await Task.Delay(4000);
        Assert.IsType<SessionStage.Ready>(session.Stage);

        await File.WriteAllTextAsync(freeze, "");
        try
        {
            await UiThread.Until(() => session.Stage.IsFinal);
            Assert.IsType<SshFailure.KeepaliveTimeout>(session.Stage.Failure);
        }
        finally
        {
            File.Delete(freeze);
        }
    }

    [LiveFact]
    public async Task A_send_stuck_on_a_dead_link_does_not_hold_up_closing()
    {
        var freeze = LiveServers.FilePath("freeze");
        var session = _transport.OpenShell(LiveServers.Real(port: LiveServers.Freezable));
        var output = new OutputReader(session);
        await session.WaitUntilReadyAsync();
        session.Write("cat > /dev/null\r"u8);
        await output.Until("cat >");

        await File.WriteAllTextAsync(freeze, "");
        try
        {
            session.Write(new byte[16 * 1024 * 1024]);
            await Task.Delay(1000);

            await session.DisconnectAsync().WaitAsync(TimeSpan.FromSeconds(2));

            await output.Finished.WaitAsync(TimeSpan.FromSeconds(1));
            Assert.Equal(new SessionStage.Closed(null), session.Stage);
        }
        finally
        {
            File.Delete(freeze);
        }
    }

    [LiveFact]
    public async Task Shells_that_exit_always_end()
    {
        for (var round = 0; round < 60; round++)
        {
            var session = _transport.OpenShell(LiveServers.Real() with { StartupCommand = "exit 3" });
            var output = new OutputReader(session);

            await output.Finished.WaitAsync(TimeSpan.FromSeconds(10));
            await UiThread.Until(() => session.Stage.IsFinal);

            Assert.Equal(new SessionStage.Closed(3), session.Stage);
        }
    }

    private static async Task<List<string>> StageNamesAsync(ISshSession session)
    {
        List<string> names = [];
        await foreach (var stage in session.ReadStagesAsync())
        {
            names.Add(stage.GetType().Name);
        }

        return names;
    }
}
