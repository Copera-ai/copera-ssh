using Renci.SshNet;

namespace CoperaSSH.Ssh;

/// <summary>An authenticated connection: notices when it ends, and asks the server from time to time whether it is there.</summary>
internal sealed class Link : IAsyncDisposable
{
    /// <summary>On a dead link a send can block until TCP gives up, and SSH.NET waits for it to say goodbye.</summary>
    private static readonly TimeSpan GoodbyeLimit = TimeSpan.FromSeconds(1);

    /// <summary>After the socket was closed under it. Only a safeguard.</summary>
    private static readonly TimeSpan CloseLimit = TimeSpan.FromSeconds(2);

    private readonly CancellationTokenSource _stop = new();
    private readonly TaskCompletionSource<SshFailure?> _ended = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly Keepalive _keepalive;
    private readonly Lazy<Task<bool>> _closing;
    private long _lastSign = Environment.TickCount64;

    internal Link(BaseClient client, Session session, Keepalive keepalive)
    {
        (Client, Session, _keepalive) = (client, session, keepalive);
        _closing = new Lazy<Task<bool>>(() => Task.Run(DisposeClientAsync));
        client.ErrorOccurred += (_, _) => End(new SshFailure.ClosedByRemote());
        session.Disconnected += (_, _) => End(new SshFailure.ClosedByRemote());
        session.RequestSuccessReceived += (_, _) => Alive();
        session.RequestFailureReceived += (_, _) => Alive();
        session.ChannelDataReceived += (_, _) => Alive();
        session.ChannelWindowAdjustReceived += (_, _) => Alive();
        if (!session.IsConnected)
        {
            End(new SshFailure.ClosedByRemote());
        }

        if (keepalive.Interval > TimeSpan.Zero)
        {
            _ = Task.Run(KeepAliveAsync);
        }
    }

    internal BaseClient Client { get; }

    internal Session Session { get; }

    /// <summary>
    /// Set while the reader is behind and the receive thread waits for it. Answers cannot arrive then, so silence says
    /// nothing about the server.
    /// </summary>
    internal Func<bool> IsPaused { get; set; } = () => false;

    /// <summary>Completes when the connection is over: with the reason, or <c>null</c> when this side ended it.</summary>
    internal Task<SshFailure?> Ended => _ended.Task;

    /// <summary>
    /// Ends the connection. When it returns <c>true</c>, SSH.NET's receive thread is gone. <c>false</c>: something in SSH.NET
    /// is stuck and is left behind.
    /// </summary>
    internal Task<bool> CloseAsync()
    {
        End(null);
        return _closing.Value;
    }

    public async ValueTask DisposeAsync() => await CloseAsync().ConfigureAwait(false);

    private async Task<bool> DisposeClientAsync()
    {
        var disposing = Task.Run(DisposeClient);
        if (await Task.WhenAny(disposing, Task.Delay(GoodbyeLimit)).ConfigureAwait(false) == disposing)
        {
            return true;
        }

        SshNetInternals.CloseSocket(Session);
        return await Task.WhenAny(disposing, Task.Delay(CloseLimit)).ConfigureAwait(false) == disposing;
    }

    private void DisposeClient()
    {
        try
        {
            Client.Dispose();
        }
#pragma warning disable CA1031 // The connection is over either way, and why it ended is already known.
        catch (Exception)
#pragma warning restore CA1031
        {
        }
    }

    private void Alive() => Volatile.Write(ref _lastSign, Environment.TickCount64);

    private void End(SshFailure? reason)
    {
        if (_ended.TrySetResult(reason))
        {
            _stop.Cancel();
        }
    }

    private async Task KeepAliveAsync()
    {
        using var timer = new PeriodicTimer(_keepalive.Interval);
        var limit = _keepalive.Interval.TotalMilliseconds * (_keepalive.MaxMissed + 0.5);
        while (!_stop.IsCancellationRequested)
        {
            try
            {
                await timer.WaitForNextTickAsync(_stop.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }

            if (IsPaused())
            {
                Alive();
            }
            else if (Environment.TickCount64 - Volatile.Read(ref _lastSign) > limit)
            {
                End(new SshFailure.KeepaliveTimeout());
            }
            else
            {
                // On a dead link the send itself can block, so it must not hold up this loop.
                _ = Task.Run(SendQuietly);
            }
        }
    }

    private void SendQuietly()
    {
        try
        {
            SshNetInternals.SendKeepalive(Session);
        }
#pragma warning disable CA1031 // The connection ended meanwhile, which is reported through Ended.
        catch (Exception)
#pragma warning restore CA1031
        {
        }
    }
}
