using System.Buffers.Binary;
using System.Collections;
using System.Diagnostics.CodeAnalysis;
using System.Net.Sockets;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text;
using Renci.SshNet;
using Renci.SshNet.Messages;
using Renci.SshNet.Messages.Connection;
using Renci.SshNet.Sftp;

namespace CoperaSSH.Ssh;

/// <summary>
/// The only place that reaches into SSH.NET internals; checked against 2026.0.1. SSH.NET's own keepalive is a message no
/// server answers, so it cannot notice a silent network. <c>SshNetInternalsTests</c> fails when an update breaks this.
/// </summary>
internal static class SshNetInternals
{
    /// <summary>The request OpenSSH clients send. Every server answers it, with success or failure.</summary>
    internal static void SendKeepalive(Session session) =>
        SendMessage(session, NewGlobalRequest("keepalive@openssh.com"u8.ToArray(), wantReply: true));

    /// <summary>Ends a send that waits for a dead link. SSH.NET's own way to close waits for that send first.</summary>
    internal static void CloseSocket(Session session) => SocketOf(session)?.Dispose();

    /// <summary>The connected session of a client. It exists also when no authentication method had to run.</summary>
    internal static Session SessionOf(BaseClient client) => (Session)GetSession(client);

    /// <summary>
    /// The server's answer to SSH_FXP_READLINK, which SSH.NET cannot ask: <see cref="StatusCode.Ok"/> for a link, or else why not.
    /// It goes out under the entry of a request SSH.NET does know, whose answer has the same form.
    /// </summary>
    internal static Task<StatusCode> ReadLinkAsync(SftpClient client, string path, CancellationToken cancellationToken)
    {
        // SSH.NET answers on the thread that receives everything: what follows must not run there.
        var answer = new TaskCompletionSource<StatusCode>(TaskCreationOptions.RunContinuationsAsynchronously);
        var session = GetSftpSession(client) ?? throw new InvalidOperationException("SFTP is not open");
        var id = NextRequestId(session);
        var request = NewRealPathRequest(
            3, id, path, Encoding.UTF8,
            new Action<object>(_ => answer.TrySetResult(StatusCode.Ok)),
            new Action<object>(response => answer.TrySetResult(StatusCodeOf(response))));
        var open = (IDictionary)Requests.GetValue(session)!;
        lock (open)
        {
            open.Add(id, request);
        }

        SendData(session, WriteReadLink(id, Encoding.UTF8.GetBytes(path)));
        return answer.Task.WaitAsync(cancellationToken);
    }

    private static byte[] WriteReadLink(uint id, byte[] path)
    {
        const byte ReadLink = 19;
        var packet = new byte[13 + path.Length];
        BinaryPrimitives.WriteInt32BigEndian(packet, 9 + path.Length);
        packet[4] = ReadLink;
        BinaryPrimitives.WriteUInt32BigEndian(packet.AsSpan(5), id);
        BinaryPrimitives.WriteInt32BigEndian(packet.AsSpan(9), path.Length);
        path.CopyTo(packet, 13);
        return packet;
    }

    /// <summary>An accessor cannot return a field whose type is not public.</summary>
    [SuppressMessage("Major Code Smell", "S3011", Justification = "As everything here.")]
    private static readonly FieldInfo Requests = Type.GetType(SftpSessionType, throwOnError: true)!
        .GetField("_requests", BindingFlags.Instance | BindingFlags.NonPublic)
        ?? throw new MissingFieldException(SftpSessionType, "_requests");

    private const string SftpSessionType = "Renci.SshNet.Sftp.SftpSession, Renci.SshNet";
    private const string StatusResponseType = "Renci.SshNet.Sftp.Responses.SftpStatusResponse, Renci.SshNet";
    private const string NameAction = "System.Action`1[[Renci.SshNet.Sftp.Responses.SftpNameResponse, Renci.SshNet]]";
    private const string StatusAction = "System.Action`1[[" + StatusResponseType + "]]";

    [UnsafeAccessor(UnsafeAccessorKind.Method, Name = "get_SftpSession")]
    [return: UnsafeAccessorType("Renci.SshNet.Sftp.ISftpSession, Renci.SshNet")]
    private static extern object? GetSftpSession(SftpClient client);

    [UnsafeAccessor(UnsafeAccessorKind.Method, Name = "get_NextRequestId")]
    private static extern uint NextRequestId([UnsafeAccessorType(SftpSessionType)] object session);

    [UnsafeAccessor(UnsafeAccessorKind.Method, Name = "SendData")]
    private static extern void SendData([UnsafeAccessorType("Renci.SshNet.SubsystemSession, Renci.SshNet")] object session, byte[] data);

    [UnsafeAccessor(UnsafeAccessorKind.Method, Name = "get_StatusCode")]
    private static extern StatusCode StatusCodeOf([UnsafeAccessorType(StatusResponseType)] object response);

    [UnsafeAccessor(UnsafeAccessorKind.Constructor)]
    [return: UnsafeAccessorType("Renci.SshNet.Sftp.Requests.SftpRealPathRequest, Renci.SshNet")]
    private static extern object NewRealPathRequest(
        uint protocolVersion, uint requestId, string path, Encoding encoding,
        [UnsafeAccessorType(NameAction)] object nameAction, [UnsafeAccessorType(StatusAction)] object statusAction);

    [UnsafeAccessor(UnsafeAccessorKind.Method, Name = "get_Session")]
    [return: UnsafeAccessorType("Renci.SshNet.ISession, Renci.SshNet")]
    internal static extern object GetSession(BaseClient client);

    [UnsafeAccessor(UnsafeAccessorKind.Field, Name = "_socket")]
    internal static extern ref Socket? SocketOf(Session session);

    [UnsafeAccessor(UnsafeAccessorKind.Constructor)]
    internal static extern GlobalRequestMessage NewGlobalRequest(byte[] name, bool wantReply);

    [UnsafeAccessor(UnsafeAccessorKind.Method, Name = "SendMessage")]
    internal static extern void SendMessage(Session session, Message message);
}
