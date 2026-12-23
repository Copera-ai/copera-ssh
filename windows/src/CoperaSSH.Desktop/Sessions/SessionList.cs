using System.ComponentModel;
using CoperaSSH.Core;
using CoperaSSH.Ssh;

namespace CoperaSSH.Desktop;

/// <summary>The sessions behind the tabs. It follows the tab bar: a tab that appears connects, one that goes disconnects.</summary>
public sealed class SessionList : ISessionOwner, IAsyncDisposable
{
    private readonly MainModel _main;
    private readonly Dictionary<Guid, SessionModel> _sessions = [];
    private readonly ISshTransport _transport;
    private readonly VaultKnownHosts _knownHosts;

    internal SessionList(MainModel main)
    {
        _main = main;
        _knownHosts = new VaultKnownHosts(main.Repository);
        _transport = main.Services.CreateTransport(_knownHosts);
        main.Tabs.PropertyChanged += OnTabsChanged;
        main.PropertyChanged += OnMainChanged;
        main.Services.Settings.PropertyChanged += OnSettingsChanged;
    }

    /// <summary>A session began or ended.</summary>
    public event EventHandler? Changed;

    public IReadOnlyCollection<SessionModel> All => _sessions.Values;

    ISshTransport IConnectionOwner.Transport => _transport;

    VaultKnownHosts IConnectionOwner.KnownHosts => _knownHosts;

    TerminalSettings IConnectionOwner.Settings => _main.Services.Settings.Current.Terminal;

    public SessionModel? Find(Guid tabId) => _sessions.GetValueOrDefault(tabId);

    async Task<ConnectionPlan?> IConnectionOwner.PlanAsync(SessionTarget target)
    {
        switch (target)
        {
            case SessionTarget.QuickConnect quick:
                return ConnectionPlan.ForQuickConnect(quick.Target);
            case SessionTarget.SavedHost saved:
                await _main.SaveAsync(); // What was typed a moment ago counts.
                try
                {
                    var snapshot = await _main.Repository.GetSnapshotAsync(saved.VaultId);
                    return snapshot.Find<Host>(saved.HostId) is { } host ? ConnectionPlan.ForHost(host, snapshot) : null;
                }
                catch (VaultRepositoryException)
                {
                    return null;
                }

            default:
                return null;
        }
    }

    async Task IConnectionOwner.EditHostAsync(SessionTarget target, Func<Host, Host> edit)
    {
        if (target is not SessionTarget.SavedHost saved)
        {
            return;
        }

        await _main.SaveAsync();
        try
        {
            var snapshot = await _main.Repository.GetSnapshotAsync(saved.VaultId);
            if (snapshot.Find<Host>(saved.HostId) is { } host)
            {
                await _main.Repository.SaveAsync(edit(host));
            }
        }
        catch (VaultRepositoryException exception)
        {
            _main.Store.LastError = exception.Message;
        }
    }

    void ISessionOwner.SetState(Guid tabId, SessionState state)
    {
        if (_main.Tabs.Find(tabId) is { } tab && tab.State != state)
        {
            _main.Tabs.SetState(tabId, state);
        }
    }

    void ISessionOwner.Close(Guid tabId) => _main.CloseTab(tabId);

    string ISessionOwner.TitleOf(Guid tabId) => _main.Tabs.Find(tabId)?.DisplayTitle ?? "";

    /// <summary>Ends every connection and waits for them.</summary>
    public async ValueTask DisposeAsync()
    {
        _main.Tabs.PropertyChanged -= OnTabsChanged;
        _main.PropertyChanged -= OnMainChanged;
        _main.Services.Settings.PropertyChanged -= OnSettingsChanged;
        foreach (var session in _sessions.Values)
        {
            session.Dispose();
        }

        _sessions.Clear();
        await _transport.DisposeAsync();
    }

    private void OnTabsChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (change.PropertyName != nameof(SessionTabs.Tabs))
        {
            return;
        }

        List<SessionModel> opened = [];
        var hasChanged = false;
        foreach (var session in _sessions.Values.Where(session => _main.Tabs.Find(session.TabId)?.Target != session.Target).ToList())
        {
            _sessions.Remove(session.TabId);
            session.Dispose();
            hasChanged = true;
        }

        foreach (var tab in _main.Tabs.Tabs.Where(tab => !tab.IsNewTabPage && !_sessions.ContainsKey(tab.Id)))
        {
            var session = new SessionModel(tab.Id, tab.Target, this);
            _sessions[tab.Id] = session;
            opened.Add(session);
            hasChanged = true;
        }

        ApplyAppearance();
        if (hasChanged)
        {
            Changed?.Invoke(this, EventArgs.Empty);
        }

        foreach (var session in opened)
        {
            _ = session.StartAsync();
        }
    }

    private void OnMainChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (change.PropertyName == nameof(MainModel.Snapshot))
        {
            _knownHosts.SetFallback(_main.Store.CurrentVaultId);
            ApplyAppearance();
        }
    }

    private void OnSettingsChanged(object? sender, PropertyChangedEventArgs change) => ApplyAppearance();

    /// <summary>A host's theme can only be read while its vault is on screen; until then it keeps the one it had.</summary>
    private void ApplyAppearance()
    {
        var settings = _main.Services.Settings.Current.Terminal;
        foreach (var session in _sessions.Values)
        {
            var host = session.Target is SessionTarget.SavedHost saved ? _main.Snapshot.Find<Host>(saved.HostId) : null;
            var isElsewhere = session.IsSavedHost && host is null;
            session.Apply(settings.ToAppearance(isElsewhere ? session.Appearance.Theme.Id : host?.TerminalTheme));
        }
    }
}
