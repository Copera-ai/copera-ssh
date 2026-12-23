using System.Diagnostics;
using System.Text;
using Renci.SshNet;
using Renci.SshNet.Messages.Connection;

namespace CoperaSSH.Ssh.Tests;

/// <summary>What the app relies on inside SSH.NET. When these fail after an update, read SshNetInternals.cs first.</summary>
public class SshNetTests
{
    [Fact]
    public void The_package_is_the_version_that_was_checked() =>
        Assert.StartsWith(
            "2026.0.1", FileVersionInfo.GetVersionInfo(typeof(SshClient).Assembly.Location).ProductVersion, StringComparison.Ordinal);

    [Fact]
    public void A_global_request_can_be_built()
    {
        var message = SshNetInternals.NewGlobalRequest(Encoding.ASCII.GetBytes("keepalive@openssh.com"), wantReply: true);

        Assert.IsType<GlobalRequestMessage>(message);
        Assert.Equal([80, 0, 0, 0, 21, .. "keepalive@openssh.com"u8, 1], message.GetBytes());
    }

    /// <summary>A missing method throws MissingMethodException; a found one gets as far as the missing session.</summary>
    [Fact]
    public void The_session_can_send_a_message() =>
        Assert.Throws<NullReferenceException>(() => SshNetInternals.SendMessage(null!, new GlobalRequestMessage()));

    [Fact]
    public void The_socket_of_a_session_can_be_closed() =>
        Assert.Throws<NullReferenceException>(() => SshNetInternals.CloseSocket(null!));

    [Fact]
    public void The_session_of_a_client_can_be_read()
    {
        using var client = new SshClient(Info());
        Assert.Null(SshNetInternals.GetSession(client)); // not connected
    }

    [Fact]
    public void A_text_from_the_server_is_cut() =>
        Assert.Equal(LogText.MaxLength + 1, LogText.Clean(new string('x', 1_000_000)).Length);

    [Fact]
    public void Legacy_algorithms_are_offered_only_on_request()
    {
        string[] legacy = ["diffie-hellman-group14-sha1", "aes128-cbc", "ssh-rsa"];

        Assert.All(legacy, name => Assert.DoesNotContain(name, Offered(legacy: false)));
        Assert.All(legacy, name => Assert.Contains(name, Offered(legacy: true)));
        Assert.DoesNotContain(Offered(legacy: true), name => name.Contains("cert", StringComparison.Ordinal));
    }

    [Fact]
    public void Known_key_types_are_asked_for_first()
    {
        var info = Info();
        Algorithms.Apply(info, legacy: false, ["ssh-rsa"]);

        Assert.Equal(["rsa-sha2-256", "rsa-sha2-512"], info.HostKeyAlgorithms.Keys.Take(2).Order());
        Assert.Contains("ssh-ed25519", info.HostKeyAlgorithms.Keys);
    }

    private static List<string> Offered(bool legacy)
    {
        var info = Info();
        Algorithms.Apply(info, legacy, []);
        return [.. info.KeyExchangeAlgorithms.Keys, .. info.Encryptions.Keys, .. info.HostKeyAlgorithms.Keys];
    }

    private static ConnectionInfo Info() => new("server.example", "user", new NoneAuthenticationMethod("user"));
}
