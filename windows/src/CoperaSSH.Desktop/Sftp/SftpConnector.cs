using System.ComponentModel;
using CoperaSSH.Core;
using CoperaSSH.Sftp;
using CoperaSSH.Ssh;

namespace CoperaSSH.Desktop;

/// <summary>
/// The connection of one pane, from its questions to the open file system. It does not reconnect by itself: a pane has
/// nothing running that would need it.
/// </summary>
public sealed class SftpConnector : ObservableObject, IConnectionScreen
{
    private readonly IConnectionOwner _owner;
    private readonly Func<ISftpConnection, IFileSystem> _open;
    private readonly Action _leave;
    private ISftpConnection? _connection;
    private ConnectionPlan? _plan;
    private string? _passwordToSave;
    private bool _askedHostKey;
    private bool _isOpen;
    private bool _isClosed;
    private int _starts;

    internal SftpConnector(
        SessionTarget target, string title, IConnectionOwner owner, Func<ISftpConnection, IFileSystem> open, Action leave)
    {
        (Target, Title, _owner, _open, _leave) = (target, title, owner, open, leave);
        Prompts.PropertyChanged += OnPromptChanged;
    }

    /// <summary>The files are there.</summary>
    internal event Action<IFileSystem>? Opened;

    /// <summary>The connection ended after it had opened.</summary>
    internal event Action? Lost;

    public SessionTarget Target { get; }

    public string Title { get; }

    public string Endpoint => _plan is null ? "SFTP" : $"SFTP {_plan.Endpoint}";

    public PromptBroker Prompts { get; } = new();

    public SessionStage? Stage { get; private set; }

    public ConnectionTrack Track => ConnectionTrack.For(
        NeedsUsername ? null : Stage, _askedHostKey, NeedsUsername || Prompts.Pending is not null, Failure is not null);

    public int? ReconnectCountdown => null;

    public IReadOnlyList<string> LogLines { get; private set; } = [];

    public bool NeedsUsername { get; private set; }

    public FailureText? Failure { get; private set; }

    public HostKeyChange? HostKeyChange => (Stage?.Failure as SshFailure.HostKeyChanged)?.Change;

    public bool OffersLegacyAlgorithms => Stage?.Failure?.SuggestsLegacyAlgorithms ?? false;

    public bool ShowsConnecting => !_isOpen;

    public async Task StartAsync()
    {
        var start = ++_starts;
        _passwordToSave = null;
        var leaving = ResetAsync();
        var plan = await _owner.PlanAsync(Target);
        await leaving;
        if (_isClosed || start != _starts)
        {
            return;
        }

        if (plan is null)
        {
            Fail(ConnectionOwnerExtensions.HostIsGone);
            return;
        }

        // A name typed without saving it is not asked for again.
        _plan = plan with { Username = plan.Username ?? _plan?.Username };
        Connect(_plan);
    }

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

    public void Answer(string text, bool savePassword)
    {
        _passwordToSave = savePassword && Prompts.Pending is PromptBroker.SecretQuestion { Prompt: AuthPrompt.Password } ? text : _passwordToSave;
        Prompts.Answer(text);
    }

    public void EnableLegacyAlgorithms()
    {
        if (_plan is { } plan)
        {
            _ = _owner.SaveLegacyAlgorithmsAsync(Target);
            _ = ConnectAgainAsync(plan with { LegacyAlgorithms = true });
        }
    }

    public async Task ReplaceHostKeyAsync()
    {
        if (HostKeyChange?.StoredEntry is { } stored)
        {
            await _owner.KnownHosts.RemoveAsync(stored.Host, stored.Port, stored.KeyType, CancellationToken.None);
        }

        if (_plan is { } plan)
        {
            await ConnectAgainAsync(plan);
        }
    }

    public void Leave() => _leave();

    /// <summary>Ends the connection and waits until it is gone. The connector is done after this.</summary>
    internal Task CloseAsync()
    {
        _isClosed = true;
        Prompts.PropertyChanged -= OnPromptChanged;
        return ResetAsync();
    }

    private async Task ConnectAgainAsync(ConnectionPlan plan)
    {
        var start = ++_starts;
        await ResetAsync();
        if (!_isClosed && start == _starts)
        {
            _plan = plan;
            Connect(plan);
        }
    }

    /// <summary>Back to before the first attempt.</summary>
    private Task ResetAsync()
    {
        Prompts.CancelAll();
        var connection = _connection;
        (_connection, Stage, Failure, NeedsUsername, _askedHostKey, _isOpen, LogLines) = (null, null, null, false, false, false, []);
        RaisePropertyChanged("");
        return connection?.DisconnectAsync() ?? Task.CompletedTask;
    }

    private void Connect(ConnectionPlan plan)
    {
        if (_owner.Prepare(plan, Prompts, size: null, out var failure) is not { } request)
        {
            NeedsUsername = failure is null;
            Fail(failure);
            return;
        }

        var connection = _owner.Transport.OpenSftp(request);
        _connection = connection;
        RaisePropertyChanged("");
        _ = FollowStagesAsync(connection);
        _ = FollowLogAsync(connection);
    }

    private void Fail(FailureText? failure)
    {
        Failure = failure;
        RaisePropertyChanged("");
    }

    private async Task FollowLogAsync(ISftpConnection connection)
    {
        await foreach (var line in connection.ReadLogAsync())
        {
            if (connection != _connection)
            {
                return;
            }

            LogLines = [.. LogLines, line];
            RaisePropertyChanged(nameof(LogLines));
        }
    }

    private async Task FollowStagesAsync(ISftpConnection connection)
    {
        await foreach (var stage in connection.ReadStagesAsync())
        {
            if (connection != _connection)
            {
                return;
            }

            Stage = stage;
            if (stage is SessionStage.Ready)
            {
                Open(connection);
            }
            else if (stage.IsFinal && _isOpen)
            {
                Lost?.Invoke();
                return;
            }
            else
            {
                Fail(stage.Failure is { } failure ? ConnectionText.For(failure)
                    : stage.IsFinal ? new FailureText("The connection ended", "The server closed the connection.") : null);
            }
        }
    }

    private void Open(ISftpConnection connection)
    {
        IFileSystem files;
        try
        {
            files = _open(connection);
        }
        catch (FileException exception)
        {
            Fail(new FailureText("SFTP is not available", exception.Message));
            return;
        }

        _isOpen = true;
        if (_passwordToSave is { } password)
        {
            _passwordToSave = null;
            _ = _owner.SavePasswordAsync(Target, password);
        }

        RaisePropertyChanged("");
        Opened?.Invoke(files);
    }

    private void OnPromptChanged(object? sender, PropertyChangedEventArgs change)
    {
        _askedHostKey |= Prompts.Pending is PromptBroker.HostKeyQuestion;
        RaisePropertyChanged("");
    }
}
