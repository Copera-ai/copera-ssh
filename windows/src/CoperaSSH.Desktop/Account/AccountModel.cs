using System.ComponentModel;
using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

/// <summary>Where the vaults are kept.</summary>
public enum AccountMode
{
    /// <summary>First launch, or after signing out.</summary>
    Undecided,

    /// <summary>On this PC only.</summary>
    LocalOnly,

    /// <summary>In an account, whatever its state.</summary>
    Account,
}

/// <summary>What the window shows instead of the vaults.</summary>
public enum AccountScreen
{
    /// <summary>The app itself.</summary>
    None,
    Loading,
    Welcome,
    SignIn,
    WaitingForBrowser,

    /// <summary>Someone else signed in, and the member before them left unsynced changes.</summary>
    ConfirmSwitch,

    /// <summary>First device of the account: why there is a recovery key.</summary>
    RecoveryIntro,
    RecoveryKey,
    RecoveryConfirm,

    /// <summary>Another device approves this PC.</summary>
    Pairing,

    /// <summary>The recovery key opens the account here.</summary>
    EnterRecoveryKey,

    /// <summary>The vaults of this PC do not open.</summary>
    LocalProblem,

    /// <summary>The copy of the account's vaults on this PC does not open.</summary>
    CacheProblem,
}

/// <summary>What the account needs from outside.</summary>
/// <param name="Session"><c>null</c>: there is no account in this run (<c>--demo</c>).</param>
public sealed record AccountServices(LocalVaultStore Local, AccountSession? Session = null, IBrowserLauncher? Browser = null)
{
    /// <summary>Of <see cref="MoveJournal"/>; <c>null</c> keeps it in memory.</summary>
    public string? MoveJournalPath { get; init; }
}

/// <summary>
/// The account as the screens see it: which one to show, the running flows, sync state and sharing. It also decides which
/// vaults the app works with. UI thread only.
/// </summary>
public sealed partial class AccountModel : ObservableObject, IAsyncDisposable
{
    private readonly AccountServices _services;
    private readonly SettingsStore _settings;
    private readonly IDialogs _dialogs;
    private readonly IShell _shell;
    private readonly RoutingVaultRepository _router;
    private readonly VaultStore _store;
    private readonly SynchronizationContext _context;
    private Task _following = Task.CompletedTask;
    private ILocalVaults? _local;
    private AccountState? _state;
    private SyncedVaultRepository? _repository;
    private CancellationTokenSource? _browserWait;
    private LocalVaultException? _localProblem;
    private string? _error;
    private string? _notice;
    private bool _isBusy;
    private bool _isSigningIn;
    private bool _isOpen;
    private bool _isStartingStore;

    public AccountModel(
        AccountServices services, SettingsStore settings, IDialogs dialogs, IShell shell, RoutingVaultRepository router, VaultStore store)
    {
        ArgumentNullException.ThrowIfNull(services);
        (_services, _settings, _dialogs, _shell, _router, _store) = (services, settings, dialogs, shell, router, store);
        _context = SynchronizationContext.Current ?? throw new InvalidOperationException("AccountModel needs a UI thread");
        if (Session is not null)
        {
            Session.StateChanged += OnStateChanged;
        }

        store.PropertyChanged += OnStoreChanged;
    }

    public AccountScreen Screen
    {
        get
        {
            if (_browserWait is not null)
            {
                return AccountScreen.WaitingForBrowser;
            }

            if (_cacheProblem is not null && (Mode == AccountMode.Account || _isSigningIn))
            {
                return AccountScreen.CacheProblem;
            }

            if (Mode != AccountMode.Account)
            {
                return _isSigningIn ? AccountScreen.SignIn
                    : Mode == AccountMode.Undecided ? AccountScreen.Welcome
                    : _localProblem is not null ? AccountScreen.LocalProblem
                    : _isOpen ? AccountScreen.None : AccountScreen.Loading;
            }

            return _state switch
            {
                null => AccountScreen.Loading,
                AccountState.SignedOut => AccountScreen.SignIn,
                AccountState.NeedsSwitchConfirmation => AccountScreen.ConfirmSwitch,
                AccountState.NeedsKeySetup =>
                    Recovery is null ? AccountScreen.RecoveryIntro : _isConfirming ? AccountScreen.RecoveryConfirm : AccountScreen.RecoveryKey,
                AccountState.NeedsDeviceApproval => _usesRecoveryKey ? AccountScreen.EnterRecoveryKey : AccountScreen.Pairing,
                _ => _isOpen && ShowsRealVault ? AccountScreen.None : AccountScreen.Loading,
            };
        }
    }

    /// <summary>Without an account in this run, the vaults of this PC are all there is.</summary>
    public AccountMode Mode => Session is null ? AccountMode.LocalOnly : _settings.Current.Account;

    /// <summary>The app may offer an account.</summary>
    public bool HasAccounts => Session is not null;

    /// <summary>Signed in and unlocked.</summary>
    public bool IsReady => _repository is not null;

    /// <summary>Who is signed in. Stays when Copera ended the sign-in, to sign in again as the same member.</summary>
    public ApiSession? User => Mode == AccountMode.Account ? Session?.User : null;

    public AccountSwitch? PendingSwitch => Session?.PendingSwitch;

    /// <summary>What is on this PC only moves into the account that signs in.</summary>
    public bool MovesLocalItems => _settings.Current.MovesLocalItems;

    public LocalVaultException? LocalProblem
    {
        get => _localProblem;
        private set => Set(ref _localProblem, value, nameof(LocalProblem));
    }

    /// <summary>An operation is running: the screens disable their buttons.</summary>
    public bool IsBusy
    {
        get => _isBusy;
        private set => Set(ref _isBusy, value, nameof(IsBusy));
    }

    /// <summary>The last failure, in words for the user.</summary>
    public string? Error
    {
        get => _error;
        set => Set(ref _error, value, nameof(Error));
    }

    /// <summary>Something that went well. The window shows it for a moment.</summary>
    public string? Notice
    {
        get => _notice;
        set => Set(ref _notice, value, nameof(Notice));
    }

    /// <summary>The vaults of this PC, while the app works with them.</summary>
    internal ILocalVaults? Local => Mode == AccountMode.Account ? null : _local;

    private AccountSession? Session => _services.Session;

    /// <summary>Not a placeholder, nor a vault that is gone: what is typed there could not be saved.</summary>
    private bool ShowsRealVault => _store.Vaults.Any(vault => vault.Id == _store.CurrentVaultId);

    /// <summary>At launch.</summary>
    public async Task StartAsync()
    {
        // The store listens only once it has loaded something. Without this, a vault that the first sync makes while the
        // store loads the account would never show.
        await StartStoreAsync();
        if (Mode == AccountMode.LocalOnly)
        {
            await OpenLocalAsync();
        }
        else if (Mode == AccountMode.Account)
        {
            await RestoreAsync();
        }
    }

    /// <summary>"Use without an account".</summary>
    public async Task UseLocalOnlyAsync()
    {
        Error = null;
        SetMode(AccountMode.LocalOnly);
        await OpenLocalAsync();
    }

    /// <summary>"Sign in to sync": shows the sign-in screen over the vaults of this PC.</summary>
    public async Task OfferSignInAsync()
    {
        Error = null;
        await _store.FlushAsync();
        await NoteLocalItemsAsync();
        _isSigningIn = true;
        Refresh();
    }

    /// <summary>Opens the browser and waits for it. Goes on by itself to the screen that is next.</summary>
    public async Task SignInAsync()
    {
        if (Session is null || _services.Browser is null || _browserWait is not null)
        {
            return;
        }

        Error = null;
        if (Mode != AccountMode.Account)
        {
            await OfferSignInAsync();
        }

        using var wait = new CancellationTokenSource();
        _browserWait = wait;
        Refresh();
        try
        {
            await Session.SignInAsync(_services.Browser, wait.Token);
            CacheProblem = null;
        }
        catch (OperationCanceledException)
        {
            // Back to the sign-in screen.
        }
        catch (SyncException exception) when (IsOfCache(exception))
        {
            CacheProblem = exception;
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            Error = AccountText.Describe(exception);
        }

        await _following;
        _browserWait = null;
        Refresh();
    }

    /// <summary>"Cancel" while the browser is open.</summary>
    public void CancelBrowser() => _browserWait?.Cancel();

    /// <summary>"Back" from the sign-in screen.</summary>
    public void LeaveSignIn()
    {
        Error = null;
        CacheProblem = null; // The file stays, and the next sign-in finds it again.
        _settings.Update(settings => settings with { MovesLocalItems = false });
        _isSigningIn = false;
        if (Mode == AccountMode.Account)
        {
            SetMode(AccountMode.Undecided);
        }

        Refresh();
    }

    /// <summary>"Continue": the changes of the member before are deleted.</summary>
    public Task ContinueSwitchAsync() => PerformAsync(() => LosingUnsentAsync(() => Session!.ContinueSwitchAsync()));

    public Task CancelSwitchAsync() => PerformAsync(() => Session!.CancelSwitchAsync());

    /// <summary>Asks first when changes would be lost.</summary>
    /// <param name="signInAgain">"Switch workspace": the browser opens right after, to choose another one.</param>
    public async Task SignOutAsync(bool signInAgain = false)
    {
        if (Session is null || IsBusy)
        {
            return;
        }

        if (signInAgain && await _dialogs.AskAsync(new ConfirmRequest(
            "Switch workspace?",
            $"You will be signed out of {User?.WorkspaceName ?? "this workspace"} on this PC, then choose another workspace in your browser. To come "
            + "back later, this PC has to be approved again or you need your recovery key.", "Sign out and switch")) != DialogChoice.Primary)
        {
            return;
        }

        await _store.FlushAsync();
        if (await Session.CountUnsyncedChangesAsync() is > 0 and var count)
        {
            var request = new ConfirmRequest(
                count == 1 ? "1 change has not synced. Sign out anyway?" : $"{count} changes have not synced. Sign out anyway?",
                AccountText.DescribeSignOut(MovesLocalItems), "Sign out anyway")
            { IsDestructive = true };
            if (await _dialogs.AskAsync(request) != DialogChoice.Primary)
            {
                return;
            }
        }

        await PerformAsync(() => LosingUnsentAsync(() => Session.SignOutAsync(force: true)));
        SetMode(AccountMode.Undecided);
        if (signInAgain)
        {
            await SignInAsync();
        }
    }

    /// <summary>"Try again" on the screen of <see cref="LocalProblem"/>.</summary>
    public Task RetryLocalAsync() => OpenLocalAsync();

    /// <summary>"Start over": deletes the vaults that do not open, after a question.</summary>
    public async Task StartOverAsync()
    {
        var request = new ConfirmRequest(
            "Delete the vaults of this PC?", "Hosts, keys and known hosts stored only on this PC are lost. This cannot be undone.",
            "Delete and start over")
        { IsDestructive = true };
        if (await _dialogs.AskAsync(request) == DialogChoice.Primary)
        {
            await PerformAsync(async () =>
            {
                await Task.Run(_services.Local.Delete);
                Journal.Clear();
            });
            await OpenLocalAsync();
        }
    }

    public async ValueTask DisposeAsync()
    {
        _store.PropertyChanged -= OnStoreChanged;
        _browserWait?.Cancel();
        StopPairing();
        if (_repository is not null)
        {
            _repository.Notified -= OnNotified;
            _repository = null; // A move that is still running deletes and reports nothing after this.
        }

        if (Session is not null)
        {
            Session.StateChanged -= OnStateChanged;
            await Session.DisposeAsync();
        }

        CloseLocal();
    }

    /// <summary>Runs one operation at a time; its failure becomes <see cref="Error"/>.</summary>
    private async Task<bool> PerformAsync(Func<Task> work)
    {
        if (IsBusy)
        {
            return false;
        }

        IsBusy = true;
        Error = null;
        try
        {
            await work();
            return true;
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            Error = AccountText.Describe(exception);
            return false;
        }
        finally
        {
            await _following; // The screen is the next one before the buttons work again.
            IsBusy = false;
        }
    }

    private Task<bool> RestoreAsync() => PerformAsync(async () =>
    {
        try
        {
            await Session!.RestoreAsync();
            CacheProblem = null;
        }
        catch (SyncException exception) when (IsOfCache(exception))
        {
            CacheProblem = exception;
        }
        finally
        {
            _state = Session!.State; // Signed out is where it started, so nothing tells.
            Refresh();
        }
    });

    private void OnStateChanged(object? sender, AccountState state) => _context.Post(_ => _following = FollowAsync(_following), null);

    /// <summary>One change after the other: opening the vaults of one state must end before the next begins.</summary>
    private async Task FollowAsync(Task before)
    {
        await before;
        try
        {
            var state = Session!.State;
            _state = state;
            if (state != AccountState.SignedOut)
            {
                _isSigningIn = false;
                SetMode(AccountMode.Account);
            }

            if (state != AccountState.NeedsKeySetup)
            {
                ForgetRecoveryKey();
            }

            if (state != AccountState.NeedsDeviceApproval)
            {
                StopPairing();
                _usesRecoveryKey = false;
            }

            if (Session.Repository != _repository)
            {
                await (Session.Repository is { } repository ? AttachAsync(repository) : DetachAsync());
            }
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            Error = AccountText.Describe(exception);
        }

        Refresh();
    }

    /// <summary>The account is unlocked: the app works with its vaults.</summary>
    private async Task AttachAsync(SyncedVaultRepository repository)
    {
        await _store.FlushAsync();
        _repository = repository;
        repository.Notified += OnNotified;
        _router.Use(repository);
        await StartStoreAsync();
        _isOpen = true;
        Refresh();
        if (MovesLocalItems)
        {
            await MoveLocalItemsAsync(MovePass.Advance);
        }
        else
        {
            CloseLocal();
        }
    }

    private async Task DetachAsync()
    {
        if (_repository is not null)
        {
            _repository.Notified -= OnNotified;
            _repository = null;
        }

        PauseMove();
        ForgetSharing();
        _isOpen = false;
        _router.Use(MemoryLocalVaults.WithPersonal()); // Nothing of the account stays on screen.
        await StartStoreAsync();
    }

    private void SetMode(AccountMode mode)
    {
        _settings.Update(settings => settings with { Account = mode });
        Refresh();
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (change.PropertyName is not (nameof(VaultStore.Vaults) or nameof(VaultStore.Snapshot)))
        {
            return;
        }

        Refresh();
        if (change.PropertyName == nameof(VaultStore.Vaults) && !_isStartingStore)
        {
            _ = LeaveMissingVaultAsync();
        }
    }

    /// <summary>The first sync made the personal vault, or this member lost the one on screen.</summary>
    private Task LeaveMissingVaultAsync() => _store.Vaults.Count == 0 || ShowsRealVault
        ? Task.CompletedTask
        : _store.SwitchVaultAsync(_store.Vaults.OrderBy(vault => vault.Kind != VaultKind.Personal).First().Id);

    /// <summary>Shows the first vault of the backend in use.</summary>
    private async Task StartStoreAsync()
    {
        _isStartingStore = true;
        try
        {
            await _store.StartAsync();
        }
        finally
        {
            _isStartingStore = false;
        }

        await LeaveMissingVaultAsync(); // The list may have come while it was starting.
    }

    /// <summary>The screen follows from almost everything here.</summary>
    private void Set<T>(ref T field, T value, string name)
    {
        SetProperty(ref field, value, name);
        Refresh();
    }

    private void Refresh()
    {
        RaisePropertyChanged(nameof(Screen));
        RaisePropertyChanged(nameof(User));
        RaisePropertyChanged(nameof(IsReady));
    }
}
