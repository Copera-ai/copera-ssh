using System.Net.Sockets;
using System.Text.RegularExpressions;
using Renci.SshNet.Common;
using Renci.SshNet.Messages.Transport;

namespace CoperaSSH.Ssh;

/// <summary>Turns the exceptions of a connection attempt into an <see cref="SshFailure"/>.</summary>
internal static partial class Failures
{
    internal static SshFailure Classify(Exception exception, ConnectionRequest request, IReadOnlyList<string> serverMethods) =>
        exception switch
        {
            SshFailureException { Failure: var failure } => failure,
            OperationCanceledException => new SshFailure.Cancelled(),
            SocketException socket => FromSocket(socket, request),
            SshAuthenticationException => new SshFailure.AuthFailed([.. serverMethods]),
            SshOperationTimeoutException or TimeoutException => new SshFailure.Timeout(),
            SshConnectionException connection => FromConnection(connection),
            AggregateException { InnerException: { } inner } => Classify(inner, request, serverMethods),
            IOException { InnerException: SocketException inner } => FromSocket(inner, request),
            _ => new SshFailure.Other(LogText.Clean(exception.Message)),
        };

    private static SshFailure FromSocket(SocketException exception, ConnectionRequest request) => exception.SocketErrorCode switch
    {
        SocketError.ConnectionRefused => new SshFailure.Refused(request.Host, request.Port),
        SocketError.TimedOut => new SshFailure.Timeout(),
        SocketError.HostNotFound or SocketError.NoData or SocketError.TryAgain or SocketError.NoRecovery =>
            new SshFailure.Dns(request.Host),
        SocketError.ConnectionReset or SocketError.ConnectionAborted or SocketError.Shutdown => new SshFailure.ClosedByRemote(),
        _ => new SshFailure.Unreachable(exception.Message),
    };

    private static SshFailure FromConnection(SshConnectionException exception)
    {
        if (exception.InnerException is SocketException)
        {
            return new SshFailure.ClosedByRemote();
        }

        // SSH.NET has no type for this; the message is the only place that names the algorithms.
        if (exception.DisconnectReason == DisconnectReason.KeyExchangeFailed
            && NoMatch().Match(exception.Message) is { Success: true } match)
        {
            return new SshFailure.Negotiation(
                match.Groups["what"].Value, [.. match.Groups["offer"].Value.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)]);
        }

        return exception.DisconnectReason is DisconnectReason.None or DisconnectReason.ConnectionLost or DisconnectReason.ByApplication
            or DisconnectReason.TooManyConnections
                ? new SshFailure.ClosedByRemote()
                : new SshFailure.Other(LogText.Clean(exception.Message));
    }

    [GeneratedRegex(@"^No matching (?<what>.+?)(?: \(server offers (?<offer>.*)\))?\.?$", RegexOptions.CultureInvariant)]
    private static partial Regex NoMatch();
}
