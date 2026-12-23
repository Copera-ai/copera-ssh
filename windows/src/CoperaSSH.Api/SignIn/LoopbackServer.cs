using System.Net;
using System.Net.Sockets;

namespace CoperaSSH.Api;

/// <summary>
/// The listener of one sign-in: <c>127.0.0.1</c>, a free port, <c>GET /oauth/callback</c> only, one use. A plain socket and
/// not <see cref="HttpListener"/>, which cannot ask for a free port.
/// </summary>
internal sealed class LoopbackServer : IDisposable
{
    /// <summary>The callback URL is a few hundred bytes.</summary>
    private const int MaxHeadBytes = 16 * 1024;

    /// <summary>Browsers open spare connections and send nothing on them.</summary>
    private static readonly TimeSpan HeadTimeout = TimeSpan.FromSeconds(10);

    private readonly TcpListener _listener;
    private readonly CallbackValidator _validator;
    private readonly CancellationTokenSource _stop = new();
    private readonly TaskCompletionSource<LoopbackCallback> _callback = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private int _accepted;

    private LoopbackServer(TcpListener listener, string state)
    {
        _listener = listener;
        var host = $"127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}";
        _validator = new CallbackValidator(host, state);
        RedirectUri = $"http://{host}{CoperaOAuth.CallbackPath}";
        _ = AcceptAsync(_stop.Token);
    }

    internal string RedirectUri { get; }

    internal static LoopbackServer Start(string state)
    {
        var listener = new TcpListener(IPAddress.Loopback, 0) { ExclusiveAddressUse = true };
        try
        {
            listener.Start();
            return new LoopbackServer(listener, state);
        }
        catch (SocketException exception)
        {
            listener.Dispose();
            throw new SignInException(SignInError.ListenerFailed, exception.SocketErrorCode.ToString(), innerException: exception);
        }
    }

    /// <summary>The first valid callback. The browser waits for <see cref="LoopbackCallback.ReplyAsync"/>.</summary>
    internal Task<LoopbackCallback> CallbackAsync(CancellationToken cancellationToken) => _callback.Task.WaitAsync(cancellationToken);

    public void Dispose()
    {
        _stop.Cancel();
        _listener.Dispose();
        _callback.TrySetCanceled();
        if (_callback.Task.IsCompletedSuccessfully)
        {
            _callback.Task.Result.Dispose();
        }
    }

    private async Task AcceptAsync(CancellationToken cancellationToken)
    {
        try
        {
            while (true)
            {
                _ = ServeAsync(await _listener.AcceptTcpClientAsync(cancellationToken), cancellationToken);
            }
        }
        catch (Exception exception) when (exception is SocketException or ObjectDisposedException or OperationCanceledException)
        {
            _callback.TrySetException(new SignInException(SignInError.ListenerFailed, "accept", innerException: exception));
            _ = _callback.Task.Exception; // observed: nobody waits any more after Dispose
        }
    }

    private async Task ServeAsync(TcpClient client, CancellationToken cancellationToken)
    {
        var handedOver = false;
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        deadline.CancelAfter(HeadTimeout);
        try
        {
            var stream = client.GetStream();
            var (head, refusal) = await ReadHeadAsync(stream, deadline.Token);
            CallbackOutcome? outcome = null;
            if (head is not null)
            {
                (outcome, refusal) = _validator.Check(head, accepting: Volatile.Read(ref _accepted) == 0);
                if (outcome is not null && Interlocked.Exchange(ref _accepted, 1) == 1)
                {
                    (outcome, refusal) = (null, 410); // lost the race against another valid callback
                }
            }

            if (outcome is not null)
            {
                handedOver = _callback.TrySetResult(new LoopbackCallback(outcome, client));
            }
            else if (refusal != 0)
            {
                await stream.WriteAsync(CallbackPages.Empty(refusal), deadline.Token);
                client.Client.Shutdown(SocketShutdown.Send);
                if (refusal == 431)
                {
                    // Closing with unread input resets the connection, and the browser would miss the answer.
                    await stream.CopyToAsync(Stream.Null, deadline.Token);
                }
            }
        }
        catch (Exception exception) when (exception is IOException or SocketException or ObjectDisposedException or OperationCanceledException)
        {
            // A connection that went away or said nothing: the real callback comes on another one.
        }
        finally
        {
            if (!handedOver)
            {
                client.Dispose();
            }
        }
    }

    /// <summary>The head, or the status to refuse with; 0 for a connection that closed without a word.</summary>
    private static async Task<(HttpRequestHead? Head, int Refusal)> ReadHeadAsync(NetworkStream stream, CancellationToken cancellationToken)
    {
        var buffer = new byte[MaxHeadBytes];
        var length = 0;
        while (length < buffer.Length)
        {
            var read = await stream.ReadAsync(buffer.AsMemory(length), cancellationToken);
            length += read;
            if (HttpRequestHead.Parse(buffer.AsSpan(0, length)) is { } head)
            {
                return (head, 0);
            }

            if (read == 0 || buffer.AsSpan(0, length).IndexOf("\r\n\r\n"u8) >= 0)
            {
                return (null, length == 0 ? 0 : 400);
            }
        }

        return (null, 431);
    }
}

/// <summary>The accepted callback and the browser connection that waits for its page.</summary>
internal sealed class LoopbackCallback(CallbackOutcome outcome, TcpClient client) : IDisposable
{
    private static readonly TimeSpan ReplyTimeout = TimeSpan.FromSeconds(5);

    internal CallbackOutcome Outcome { get; } = outcome;

    /// <summary>Never fails: a browser that is gone does not change how the sign-in ended.</summary>
    internal async Task ReplyAsync(CallbackPage page)
    {
        using var deadline = new CancellationTokenSource(ReplyTimeout);
        try
        {
            await client.GetStream().WriteAsync(CallbackPages.Render(page), deadline.Token);
            client.Client.Shutdown(SocketShutdown.Send);
        }
        catch (Exception exception) when (exception is IOException or SocketException or InvalidOperationException or OperationCanceledException)
        {
            // The tab was closed.
        }
    }

    public void Dispose() => client.Dispose();
}
