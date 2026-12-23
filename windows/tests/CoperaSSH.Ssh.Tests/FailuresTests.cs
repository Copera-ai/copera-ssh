using System.Net.Sockets;
using Renci.SshNet.Common;
using Renci.SshNet.Messages.Transport;

namespace CoperaSSH.Ssh.Tests;

public class FailuresTests
{
    public static TheoryData<Exception, SshFailure> Cases => new()
    {
        { new SocketException((int)SocketError.ConnectionRefused), new SshFailure.Refused("server.example", 2222) },
        { new SocketException((int)SocketError.HostNotFound), new SshFailure.Dns("server.example") },
        { new SocketException((int)SocketError.TimedOut), new SshFailure.Timeout() },
        { new SocketException((int)SocketError.ConnectionReset), new SshFailure.ClosedByRemote() },
        { new SshOperationTimeoutException("x"), new SshFailure.Timeout() },
        { new TimeoutException(), new SshFailure.Timeout() },
        { new OperationCanceledException(), new SshFailure.Cancelled() },
        { new SshAuthenticationException("x"), new SshFailure.AuthFailed(["publickey", "password"]) },
        { new SshConnectionException("x", DisconnectReason.ConnectionLost), new SshFailure.ClosedByRemote() },
        { new AggregateException(new TimeoutException()), new SshFailure.Timeout() },
        { new IOException("x", new SocketException((int)SocketError.ConnectionReset)), new SshFailure.ClosedByRemote() },
        {
            new SshConnectionException(
                "No matching key exchange algorithm (server offers a-sha1, b-sha1)", DisconnectReason.KeyExchangeFailed),
            new SshFailure.Negotiation("key exchange algorithm", ["a-sha1", "b-sha1"])
        },
        { new InvalidOperationException("odd\u001b[2J"), new SshFailure.Other("odd[2J") },
    };

    [Theory]
    [MemberData(nameof(Cases), DisableDiscoveryEnumeration = true)]
    public void Exceptions_are_classified(Exception exception, SshFailure expected) =>
        Assert.Equal(expected, Failures.Classify(exception, Requests.To(port: 2222), ["publickey", "password"]));

    [Fact]
    public void Only_network_trouble_is_transient()
    {
        SshFailure[] transient =
        [
            new SshFailure.Timeout(), new SshFailure.ClosedByRemote(), new SshFailure.KeepaliveTimeout(),
            new SshFailure.Unreachable("x"), new SshFailure.Refused("h", 22),
        ];
        SshFailure[] decided =
        [
            new SshFailure.Dns("h"), new SshFailure.AuthFailed([]), new SshFailure.HostKeyRejected(), new SshFailure.Cancelled(),
            new SshFailure.Setup("x"), new SshFailure.Other("x"), new SshFailure.Negotiation("x", []),
            new SshFailure.HostKeyChanged(new HostKeyChange("h", "RSA", "a", "b", null)),
        ];

        Assert.All(transient, failure => Assert.True(failure.IsTransient));
        Assert.All(decided, failure => Assert.False(failure.IsTransient));
        Assert.Single(decided, failure => failure.SuggestsLegacyAlgorithms);
    }

    [Theory]
    [InlineData("Welcome\r\nback", "Welcome back")]
    [InlineData("a\u001b]0;x\u0007b", "a]0;xb")]
    [InlineData("user\u202Etxt", "usertxt")]
    [InlineData(null, "")]
    public void Server_text_loses_what_could_forge_it(string? text, string expected) => Assert.Equal(expected, LogText.Clean(text));
}
