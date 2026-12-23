using CoperaSSH.Core;

namespace CoperaSSH.Ssh;

/// <summary>
/// The connection of one tab, for the connecting screen, the error view and the reconnect bar. Create and use it on the
/// UI thread; every event and property change arrives there.
/// </summary>
public sealed class ConnectionController(
    ISshTransport transport, ConnectionRequest request, IKnownHostsStore knownHosts, ReconnectPolicy? policy = null) : ObservableObject
{
    private readonly ReconnectPolicy _policy = policy ?? ReconnectPolicy.Standard;
    private int _generation;
    private int _countdown;

    /// <summary>The user ended it. How the session ends after that no longer matters, not even when it dropped just before.</summary>
    private bool _stopped;

    /// <summary>A shell connection was started. Attach it to the terminal; its output starts once the shell opens.</summary>
    public event Action<ISshSession>? SessionStarted;

    /// <summary>The user allowed legacy algorithms here. Store it with the host.</summary>
    public event Action? LegacyAlgorithmsEnabled;

    public ConnectionRequest Request
    {
        get;
        private set => SetProperty(ref field, value);
    } = request;

    /// <summary><c>null</c> before the first <see cref="Connect"/>.</summary>
    public SessionStage? Stage
    {
        get;
        private set => SetProperty(ref field, value);
    }

    /// <summary>The current session, or the last one.</summary>
    public ISshSession? Session
    {
        get;
        private set => SetProperty(ref field, value);
    }

    /// <summary>Seconds until the next automatic attempt; <c>null</c> when none is planned.</summary>
    public int? ReconnectCountdown
    {
        get;
        private set => SetProperty(ref field, value);
    }

    /// <summary>Automatic attempts since the last successful authentication.</summary>
    public int Attempt
    {
        get;
        private set => SetProperty(ref field, value);
    }

    /// <summary>For "Show logs": the current session's log, or the last one's.</summary>
    public IReadOnlyList<string> LogLines
    {
        get;
        private set => SetProperty(ref field, value);
    } = [];

    /// <summary>Connects now. A connection that is still open is closed first.</summary>
    public void Connect()
    {
        CancelReconnect();
        _stopped = false;
        var generation = ++_generation;
        _ = Session?.DisconnectAsync();
        LogLines = [];
        var session = transport.OpenShell(Request);
        Session = session;
        Stage = session.Stage;
        SessionStarted?.Invoke(session);
        _ = FollowLogAsync(session, generation);
        _ = FollowStagesAsync(session, generation);
    }

    /// <summary>The Reconnect button: the automatic attempts start over.</summary>
    public void Reconnect()
    {
        Attempt = 0;
        Connect();
    }

    public void CancelReconnect()
    {
        _countdown++;
        ReconnectCountdown = null;
    }

    /// <summary>Closes the connection and plans no other. Also for closing the tab.</summary>
    public async Task DisconnectAsync()
    {
        _stopped = true;
        CancelReconnect();
        if (Session is { } session)
        {
            await session.DisconnectAsync();
        }
    }

    /// <summary>From the error view of a <see cref="SshFailure.Negotiation"/>.</summary>
    public void EnableLegacyAlgorithmsAndRetry()
    {
        Request = Request with { LegacyAlgorithms = true };
        LegacyAlgorithmsEnabled?.Invoke();
        Reconnect();
    }

    /// <summary>
    /// "Replace key and connect" of the changed-key dialog: forgets the stored key. The new one is then shown to the user
    /// as an unknown key. Throws what the store throws; nothing is connected then.
    /// </summary>
    public async Task ReplaceHostKeyAndReconnectAsync()
    {
        if (Stage?.Failure is SshFailure.HostKeyChanged { Change.StoredEntry: { } stored })
        {
            await knownHosts.RemoveAsync(stored.Host, stored.Port, stored.KeyType, CancellationToken.None);
        }

        Reconnect();
    }

    private async Task FollowLogAsync(ISshSession session, int generation)
    {
        await foreach (var line in session.ReadLogAsync())
        {
            if (generation != _generation)
            {
                return;
            }

            LogLines = [.. LogLines, line];
        }
    }

    private async Task FollowStagesAsync(ISshSession session, int generation)
    {
        await foreach (var stage in session.ReadStagesAsync())
        {
            if (generation != _generation)
            {
                return;
            }

            if (stage is SessionStage.Authenticated)
            {
                Attempt = 0;
            }

            Stage = stage;
        }

        if (generation == _generation && !_stopped && Stage?.Failure is { } failure && _policy.ShouldReconnect(failure, Attempt + 1))
        {
            Attempt++;
            await ReconnectAfterAsync(_policy.DelayBefore(Attempt));
        }
    }

    private async Task ReconnectAfterAsync(TimeSpan delay)
    {
        var countdown = ++_countdown;
        await foreach (var seconds in ReconnectPolicy.CountDownAsync(delay))
        {
            if (countdown != _countdown)
            {
                return;
            }

            ReconnectCountdown = seconds;
        }

        Connect();
    }
}
