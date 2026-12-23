using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Keys;

namespace CoperaSSH.Ssh.Tests;

public class InternalTests
{
    [Fact]
    public async Task Readers_of_a_history_get_everything_in_order()
    {
        var history = new History<int>();
        history.Add(1);
        var reading = ReadAllAsync(history);
        for (var number = 2; number < 200; number++)
        {
            history.Add(number);
        }

        history.Add(200, last: true);
        history.Add(201);

        Assert.Equal(Enumerable.Range(1, 200), await reading.WaitAsync(TimeSpan.FromSeconds(5)));
        Assert.Equal(200, (await ReadAllAsync(history)).Count);
    }

    [Fact]
    public async Task Too_much_unread_output_stops_the_receiver_until_it_is_read()
    {
        using var gate = new OutputGate();
        var receiving = Task.Run(() => gate.Add((int)OutputGate.HighWater + 1));
        await UiThread.Until(() => gate.IsClosed);
        Assert.False(receiving.IsCompleted);

        gate.Remove((int)(OutputGate.HighWater - OutputGate.LowWater));
        Assert.True(gate.IsClosed);
        gate.Remove(2);

        await receiving.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.False(gate.IsClosed);
    }

    [Fact]
    public async Task The_end_of_a_shell_frees_a_waiting_receiver()
    {
        using var gate = new OutputGate();
        var receiving = Task.Run(() => gate.Add((int)OutputGate.HighWater + 1));
        await UiThread.Until(() => gate.IsClosed);

        gate.Release();

        await receiving.WaitAsync(TimeSpan.FromSeconds(5));
        gate.Add((int)OutputGate.HighWater);
    }

    [Fact]
    public void Reconnect_delays_grow_up_to_the_limit()
    {
        var policy = ReconnectPolicy.Standard;

        Assert.Equal([2, 4, 8, 16, 32, 60, 60], Enumerable.Range(1, 7).Select(attempt => policy.DelayBefore(attempt).TotalSeconds));
        Assert.True(policy.ShouldReconnect(new SshFailure.Timeout(), 5));
        Assert.False(policy.ShouldReconnect(new SshFailure.Timeout(), 6));
        Assert.False(policy.ShouldReconnect(new SshFailure.AuthFailed([]), 1));
        Assert.False(ReconnectPolicy.Never.ShouldReconnect(new SshFailure.Timeout(), 1));
    }

    [Fact]
    public async Task The_countdown_ends_at_zero()
    {
        List<int> seconds = [];
        await foreach (var left in ReconnectPolicy.CountDownAsync(TimeSpan.FromSeconds(1.2)))
        {
            seconds.Add(left);
        }

        Assert.Equal([2, 1, 0], seconds);
    }

    [Fact]
    public async Task A_shell_ignores_input_before_it_is_open()
    {
        await using var session = new ShellSession(Requests.To(), new InMemoryKnownHostsStore());

        session.Write("ls\r"u8);
        session.Resize(0, 10);
        session.Resize(100, 30);

        Assert.IsType<SessionStage.Resolving>(session.Stage);
    }

    [Fact]
    public async Task The_output_ends_when_no_shell_opened()
    {
        using var key = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519);
        var locked = SshIdentity.FromKey(new KeyItem
        {
            VaultId = ObjectId.Parse("0123456789abcdef01234567"),
            Label = "Key",
            KeyType = "ssh-ed25519",
            PrivateKey = key.ToOpenSshText("passphrase"),
        });
        await using var transport = new SshTransport(new InMemoryKnownHostsStore());

        // Closing the passphrase question ends the attempt before the network.
        var session = transport.OpenShell(Requests.To() with { Identity = locked });
        await foreach (var chunk in session.ReadOutputAsync().WithCancellation(new CancellationTokenSource(5000).Token))
        {
            Assert.Fail($"{chunk.Length} bytes of output");
        }

        Assert.IsType<SshFailure.Cancelled>(session.Stage.Failure);
    }

    [Fact]
    public async Task A_disposed_transport_opens_nothing()
    {
        var transport = new SshTransport(new InMemoryKnownHostsStore());
        await transport.DisposeAsync();

        Assert.Throws<ObjectDisposedException>(() => transport.OpenShell(Requests.To()));
    }

    private static async Task<List<int>> ReadAllAsync(History<int> history)
    {
        List<int> items = [];
        await foreach (var item in history.ReadAsync(default))
        {
            items.Add(item);
        }

        return items;
    }
}
