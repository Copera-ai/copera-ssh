using CoperaSSH.Keys;

namespace CoperaSSH.Ssh.Tests;

public class SlowKeyTests
{
    [Fact]
    public async Task Disconnecting_does_not_wait_for_a_slow_key()
    {
        await using var transport = new SshTransport(new InMemoryKnownHostsStore());
        using var key = ParsedPrivateKey.Parse(SlowKey());
        var session = transport.OpenShell(Requests.To() with { Identity = new SshIdentity("slow", key, "passphrase") });
        await Task.Delay(300);
        Assert.IsType<SessionStage.Resolving>(session.Stage); // the key comes before the network

        await session.DisconnectAsync().WaitAsync(TimeSpan.FromSeconds(1));

        Assert.IsType<SshFailure.Cancelled>(session.Stage.Failure);
    }

    /// <summary>A PuTTY file that asks for seconds of work. Its contents are noise: the work comes before any check.</summary>
    private static string SlowKey() => $"""
        PuTTY-User-Key-File-3: ssh-ed25519
        Encryption: aes256-cbc
        Comment: slow
        Public-Lines: 1
        {Convert.ToBase64String([0, 0, 0, 11, .. "ssh-ed25519"u8, 0, 0, 0, 32, .. new byte[32]])}
        Key-Derivation: Argon2id
        Argon2-Memory: 262144
        Argon2-Passes: 8
        Argon2-Parallelism: 1
        Argon2-Salt: {new string('0', 32)}
        Private-Lines: 1
        {Convert.ToBase64String(new byte[48])}
        Private-MAC: {new string('0', 64)}
        """;
}
