using System.ComponentModel;
using CoperaSSH.Core;
using CoperaSSH.Ssh;
using CoperaSSH.Terminal;

namespace CoperaSSH.Desktop;

/// <summary>What a session needs from the app around it.</summary>
internal interface ISessionOwner : IConnectionOwner
{
    void SetState(Guid tabId, SessionState state);

    void Close(Guid tabId);

    string TitleOf(Guid tabId);
}

/// <summary>
/// One session tab: its plan, the questions of the connection, the connection and the terminal, which lives as long as the
/// tab and keeps its scrollback across reconnects. A change of anything but the log raises a change of every property.
/// </summary>
public sealed class SessionModel : ObservableObject, IConnectionScreen, IDisposable
{
    private readonly ISessionOwner _owner;
    private readonly TerminalPort _port = new();
    private ConnectionController? _controller;
    private ConnectionPlan? _plan;
    private string? _passwordToSave;
    private int _starts;
    private bool _isClosed;
    private bool _isNoticeHidden;

    internal SessionModel(Guid tabId, SessionTarget target, ISessionOwner owner)
    {
        (TabId, Target, _owner) = (tabId, target, owner);
        Terminal = new TerminalBridge(_port, owner.Settings.ToAppearance(null));
        Prompts.PropertyChanged += OnPromptChanged;
    }

    public Guid TabId { get; }

    public SessionTarget Target { get; }

    public PromptBroker Prompts { get; } = new();

    public TerminalBridge Terminal { get; }

    public TerminalAppearance Appearance { get; private set; } = new();

    public string Title => _owner.TitleOf(TabId);

    public string Endpoint => _plan is null ? "SSH" : $"SSH {_plan.Endpoint}";

    public bool IsSavedHost => Target is SessionTarget.SavedHost;

    public SessionStage? Stage => _controller?.Stage;

    /// <summary>Seconds until the next automatic attempt.</summary>
    public int? ReconnectCountdown => _controller?.ReconnectCountdown;

    public IReadOnlyList<string> LogLines => _controller?.LogLines ?? [];

    /// <summary>No user name anywhere in the host's groups: ask for one.</summary>
    public bool NeedsUsername { get; private set; }

    /// <summary>The connection cannot start, or failed.</summary>
    public FailureText? Failure { get; private set; }

    /// <summary>The server's key is not the trusted one.</summary>
    public HostKeyChange? HostKeyChange => (Stage?.Failure as SshFailure.HostKeyChanged)?.Change;

    public bool OffersLegacyAlgorithms => Stage?.Failure?.SuggestsLegacyAlgorithms ?? false;

    /// <summary>A shell was open at least once: from then on the terminal stays on screen.</summary>
    public bool HadShell { get; private set; }

    public bool AskedHostKey { get; private set; }

    public ConnectionTrack Track => ConnectionTrack.For(
        NeedsUsername ? null : Stage, AskedHostKey, NeedsUsername || Prompts.Pending is not null, Failure is not null);

    /// <summary>The connecting screen. Once there is a terminal, only when something needs the user.</summary>
    public bool ShowsConnecting =>
        !HadShell || NeedsUsername || Prompts.Pending is not null || HostKeyChange is not null || (Failure is not null && Stage?.Failure is null);

    /// <summary>The notice over the terminal of a dropped connection.</summary>
    public bool ShowsDisconnected => HadShell && !ShowsConnecting && !_isNoticeHidden && Stage is not (SessionStage.Ready or SessionStage.Closed);

    /// <summary>A new connection is being opened in this tab.</summary>
    public bool IsReconnecting => HadShell && ReconnectCountdown is null && Stage is { IsFinal: false } and not SessionStage.Ready;

    /// <summary>Where the page's messages go; set by the view that shows the terminal.</summary>
    public void ConnectPage(Action<string> post) => _port.Sink = post;

    /// <summary>Connects with the host as it is in the vault now.</summary>
    public async Task StartAsync()
    {
        var start = ++_starts;
        Prompts.CancelAll();
        (NeedsUsername, Failure, AskedHostKey, _isNoticeHidden, _passwordToSave) = (false, null, false, false, null);
        var plan = await _owner.PlanAsync(Target);
        if (_isClosed || start != _starts)
        {
            return;
        }

        if (plan is null)
        {
            Fail(ConnectionOwnerExtensions.HostIsGone);
            return;
        }

        // A name typed for a quick connection is not asked for again.
        _plan = !IsSavedHost && plan.Username is null ? plan with { Username = _plan?.Username } : plan;
        Connect(_plan);
    }

    /// <summary>The answer to <see cref="NeedsUsername"/>.</summary>
    public async Task ProvideUsernameAsync(string name, bool save)
    {
        if (name.NonBlank() is not { } username || _plan is null)
        {
            return;
        }

        NeedsUsername = false;
        _plan = _plan with { Username = username };
        Connect(_plan);
        if (save)
        {
            await _owner.SaveUsernameAsync(Target, username);
        }
    }

    /// <summary>Answers a password or another question. A password is saved once the server accepted it.</summary>
    public void Answer(string text, bool savePassword)
    {
        _passwordToSave = savePassword && Prompts.Pending is PromptBroker.SecretQuestion { Prompt: AuthPrompt.Password } ? text : _passwordToSave;
        Prompts.Answer(text);
    }

    public void Reconnect()
    {
        _isNoticeHidden = false;
        _controller?.Reconnect();
    }

    public void HideDisconnected()
    {
        _isNoticeHidden = true;
        _controller?.CancelReconnect();
        Changed();
    }

    public void EnableLegacyAlgorithms() => _controller?.EnableLegacyAlgorithmsAndRetry();

    /// <summary>Forgets the trusted key. The new one is then asked about as any unknown key.</summary>
    public async Task ReplaceHostKeyAsync()
    {
        if (_controller is { } controller)
        {
            await controller.ReplaceHostKeyAndReconnectAsync();
        }
    }

    public void Leave() => _owner.Close(TabId);

    /// <summary>Ends the connection. The model is done after this.</summary>
    public void Dispose()
    {
        _isClosed = true;
        Prompts.PropertyChanged -= OnPromptChanged;
        Prompts.CancelAll();
        LeaveController();
        Terminal.Dispose();
    }

    internal void Apply(TerminalAppearance appearance)
    {
        if (Appearance != appearance)
        {
            Appearance = appearance;
            Terminal.Apply(appearance);
            Changed();
        }
    }

    private void Connect(ConnectionPlan plan)
    {
        if (_owner.Prepare(plan, Prompts, Terminal.Size, out var failure) is not { } request)
        {
            NeedsUsername = failure is null;
            Fail(failure);
            return;
        }

        LeaveController();
        _controller = new ConnectionController(_owner.Transport, request, _owner.KnownHosts);
        _controller.SessionStarted += OnSessionStarted;
        _controller.LegacyAlgorithmsEnabled += OnLegacyAlgorithmsEnabled;
        _controller.PropertyChanged += OnControllerChanged;
        _controller.Connect();
    }

    private void LeaveController()
    {
        if (_controller is { } controller)
        {
            controller.SessionStarted -= OnSessionStarted;
            controller.LegacyAlgorithmsEnabled -= OnLegacyAlgorithmsEnabled;
            controller.PropertyChanged -= OnControllerChanged;
            _controller = null;
            _ = controller.DisconnectAsync();
        }
    }

    /// <summary>Every attempt, also the automatic ones.</summary>
    private void OnSessionStarted(ISshSession session)
    {
        AskedHostKey = false;
        Terminal.Attach(session);
        Changed();
    }

    private void Fail(FailureText? failure)
    {
        LeaveController();
        Failure = failure;
        Changed();
    }

    private void OnLegacyAlgorithmsEnabled() => _ = _owner.SaveLegacyAlgorithmsAsync(Target);

    private void OnPromptChanged(object? sender, PropertyChangedEventArgs change)
    {
        AskedHostKey |= Prompts.Pending is PromptBroker.HostKeyQuestion;
        Changed();
    }

    private void OnControllerChanged(object? sender, PropertyChangedEventArgs change)
    {
        switch (change.PropertyName)
        {
            case nameof(ConnectionController.LogLines):
                RaisePropertyChanged(nameof(LogLines));
                return;
            case nameof(ConnectionController.Stage):
                Failure = Stage?.Failure is { } failure ? ConnectionText.For(failure) : null;
                if (Stage is SessionStage.Ready)
                {
                    HadShell = true;
                    SavePassword();
                }

                break;
        }

        Changed();
        if (change.PropertyName == nameof(ConnectionController.Stage) && HadShell && Stage is SessionStage.Closed)
        {
            Leave(); // "exit" in the shell.
        }
    }

    private void SavePassword()
    {
        if (_passwordToSave is { } password)
        {
            _passwordToSave = null;
            _ = _owner.SavePasswordAsync(Target, password);
        }
    }

    private void Changed()
    {
        _owner.SetState(TabId, State);
        RaisePropertyChanged("");
    }

    private SessionState State =>
        Stage is SessionStage.Ready or SessionStage.Closed && HadShell ? SessionState.Connected
        : HadShell ? SessionState.Disconnected
        : Failure is not null || Stage is { IsFinal: true } ? SessionState.Failed
        : SessionState.Connecting;

    /// <summary>The page of the terminal. Nothing is sent before it said hello, so the view has set the sink by then.</summary>
    private sealed class TerminalPort : ITerminalPage
    {
        internal Action<string>? Sink { get; set; }

        public void Post(string json) => Sink?.Invoke(json);
    }
}
