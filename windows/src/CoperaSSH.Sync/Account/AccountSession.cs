using System.Diagnostics;
using System.Runtime.ExceptionServices;
using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>
/// The account on this PC (docs/E2E.md §4, §5): sign in and out, first setup, unlock at launch, recovery key, devices. Owns
/// the cache and the <see cref="SyncedVaultRepository"/>.
/// </summary>
/// <remarks>
/// Safe to call from any thread. One operation runs at a time, off the caller's thread; the others wait for it.
/// </remarks>
public sealed partial class AccountSession : IAsyncDisposable
{
    private readonly ISyncApi _api;
    private readonly IKeyStore _keyStore;
    private readonly AccountOptions _options;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private AccountContext? _context;
    private SyncCache? _cache;
    private PendingSetup? _setup;

    public AccountSession(ISyncApi api, IKeyStore keyStore, AccountOptions options)
    {
        ArgumentNullException.ThrowIfNull(api);
        _api = api;
        _keyStore = keyStore;
        _options = options;
        api.SignedOut += OnSignInEnded;
    }

    /// <summary>Raised on a background thread.</summary>
    public event EventHandler<AccountState>? StateChanged;

    public AccountState State { get; private set; } = AccountState.SignedOut;

    /// <summary>Who is signed in, with this PC's device id. Offline, as last seen.</summary>
    public ApiSession? User { get; private set; }

    /// <summary>In <see cref="AccountState.NeedsSwitchConfirmation"/>.</summary>
    public AccountSwitch? PendingSwitch { get; private set; }

    /// <summary>The vaults, in <see cref="AccountState.Ready"/>.</summary>
    public SyncedVaultRepository? Repository { get; private set; }

    internal ISyncApi Api => _api;

    internal TimeSpan PollInterval => _options.PollInterval;

    /// <summary>
    /// At launch. Unlocks without a network when the keys and the cache are here (§4.5 is checked against the cached bundle),
    /// else goes on as <see cref="SignInAsync"/> does after the browser.
    /// </summary>
    public Task RestoreAsync() => RunAsync(async () =>
    {
        Require(AccountState.SignedOut);
        if (!_api.IsSignedIn)
        {
            return;
        }

        if (_keyStore.LoadAccountKey() is { } stored)
        {
            var cache = OpenCache();
            if (!cache.IsSignInUnchecked && cache.GetAccount() is { } account
                && account.Session.UserId == stored.UserId && account.Session.DeviceId == stored.DeviceId)
            {
                Unlock(stored.AccountKey, account, cache);
                return;
            }

            stored.AccountKey.Dispose();
        }

        await EstablishAsync();
    });

    /// <summary>
    /// "Sign in with Copera" in the browser. The member and the workspace are chosen there. A cancelled token stops waiting
    /// for the browser.
    /// </summary>
    public Task SignInAsync(IBrowserLauncher browser, CancellationToken cancellationToken = default) => RunAsync(async () =>
    {
        Require(AccountState.SignedOut);
        OpenCache().IsSignInUnchecked = true;
        await _api.SignInAsync(browser, cancellationToken: cancellationToken);
        await EstablishAsync();
    });

    /// <summary>For automation: tokens made elsewhere instead of the browser.</summary>
    public Task SignInAsync(string accessToken, string refreshToken) => RunAsync(async () =>
    {
        Require(AccountState.SignedOut);
        OpenCache().IsSignInUnchecked = true;
        _api.AdoptTokens(accessToken, refreshToken);
        await EstablishAsync();
    });

    /// <summary>
    /// "Continue": deletes the keys and the cache of the member before, unsynced changes included, and goes on signing in.
    /// Without a connection nothing is deleted, and the question stays.
    /// </summary>
    public Task ContinueSwitchAsync() => RunAsync(async () =>
    {
        Require(AccountState.NeedsSwitchConfirmation);
        try
        {
            await EstablishAsync(confirmed: PendingSwitch);
        }
        catch when (PendingSwitch is null)
        {
            SetState(AccountState.SignedOut); // They are gone. What failed came after, and signing in again goes on from there.
            throw;
        }
    });

    /// <summary>
    /// "Cancel": ends the new sign-in. The keys, the cache and the changes of the member before stay, and they go on when they
    /// sign in again.
    /// </summary>
    public Task CancelSwitchAsync() => RunAsync(async () =>
    {
        Require(AccountState.NeedsSwitchConfirmation);
        try
        {
            await _api.SignOutAsync();
        }
        finally
        {
            PendingSwitch = null;
            SetState(AccountState.SignedOut);
        }
    });

    /// <summary>§4.3 steps 1–3, in memory. Show the key, then call <see cref="CompleteSetupAsync"/>.</summary>
    public Task<RecoveryKeyConfirmation> BeginSetupAsync() => RunAsync(() =>
    {
        Require(AccountState.NeedsKeySetup);
        var (userId, deviceId) = Binding();
        _setup?.Dispose();
        _setup = null;
        var deviceKey = _keyStore.GenerateDeviceKey();
        _setup = new PendingSetup(AccountSetup.Create(userId, deviceId, deviceKey), deviceKey, AccountSetup.ConfirmationGroups());
        return Task.FromResult(new RecoveryKeyConfirmation(_setup.Keys.RecoveryKey.Encoded, _setup.Groups));
    });

    /// <summary>
    /// Checks the groups the user typed, uploads the keys and unlocks. The personal vault is made by the first sync, so a
    /// setup interrupted here still gets one.
    /// </summary>
    public Task CompleteSetupAsync(IReadOnlyDictionary<int, string> typedGroups) => RunAsync(async () =>
    {
        ArgumentNullException.ThrowIfNull(typedGroups);
        if (_setup is not { } setup)
        {
            throw new SyncException(SyncError.InvalidState, "no setup");
        }

        var groups = setup.Keys.RecoveryKey.Encoded.Split('-');
        if (setup.Groups.Any(index => typedGroups.GetValueOrDefault(index).NonBlank()?.ToUpperInvariant() != groups[index]))
        {
            throw new SyncException(SyncError.RecoveryConfirmationMismatch);
        }

        // Kept before the upload: if the answer is lost, the grant on the server still opens with it.
        _keyStore.SaveDeviceKey(setup.DeviceKey);
        ApiKeyBundle bundle;
        try
        {
            bundle = await _api.PutKeyBundleAsync(setup.Keys.Upload.ToApi(), setup.Keys.AccountKey.OwnerProofHeader);
        }
        catch (ApiException exception) when (exception.Code == ApiErrorCode.KeysExist)
        {
            // Another device was faster, or this is a second try after a lost answer. The device key tells which.
            await ResolveKeysAsync(User! with { HasKeys = true });
            if (State == AccountState.Ready)
            {
                return;
            }

            DropSetup();
            throw;
        }

        using var accountKey = setup.Keys.AccountKey.Export();
        DropSetup();
        StoreAndUnlock(new AccountKey(accountKey.Span), bundle);
    });

    /// <summary>"Use recovery key" (§5.4): opens the account's keys and grants them to this PC.</summary>
    public Task RecoverAsync(string recoveryKey) => RunAsync(async () =>
    {
        Require(AccountState.NeedsDeviceApproval);
        var (userId, deviceId) = Binding();
        var bundle = await _api.GetKeyBundleAsync() ?? throw new SyncException(SyncError.InvalidState, "no keys");
        using var deviceKey = GetOrCreateDeviceKey();
        AccountKey accountKey;
        DeviceGrant grant;
        try
        {
            (accountKey, var identityKey, grant) = RecoveryPath.Recover(recoveryKey, bundle.ToCrypto(), userId, deviceId, deviceKey);
            identityKey.Dispose();
        }
        catch (VaultCryptoException exception)
        {
            var isTypo = exception.Error is VaultCryptoError.Checksum or VaultCryptoError.InvalidInput;
            throw new SyncException(isTypo ? SyncError.RecoveryKeyTypo : SyncError.WrongRecoveryKey, innerException: exception);
        }

        try
        {
            await _api.PutDeviceKeysAsync(Base64Url.Encode(deviceKey.PublicKey), grant.ToApi(), accountKey.OwnerProofHeader);
        }
        catch
        {
            accountKey.Dispose();
            throw;
        }

        StoreAndUnlock(accountKey, bundle);
    });

    /// <summary>
    /// A new recovery key, to show once. The previous one stops working. When no answer came, it is returned not confirmed:
    /// show <see cref="RecoveryKeyChange.UnconfirmedMessage"/> with it, and later
    /// <see cref="SyncedVaultRepository.RecoveryKeyNotice"/> says which key works.
    /// </summary>
    /// <exception cref="SyncException">
    /// <see cref="SyncError.RecoveryKeyChangedElsewhere"/>. Any other failure means that the previous key goes on working.
    /// </exception>
    public Task<RecoveryKeyChange> RotateRecoveryKeyAsync() =>
        RunAsync(() => (Repository ?? throw new SyncException(SyncError.Locked)).RotateRecoveryKeyAsync());

    public Task<IReadOnlyList<ApiDevice>> GetDevicesAsync(CancellationToken cancellationToken = default) => _api.GetDevicesAsync(cancellationToken);

    /// <summary>
    /// Ends a device's sign-in and access (§5.6); this PC's own signs out here. Say: "This device can no longer sign in. If it
    /// may have been compromised, anything it could read should be treated as exposed."
    /// </summary>
    public async Task RevokeDeviceAsync(ObjectId deviceId)
    {
        if (deviceId == User?.DeviceId)
        {
            await SignOutAsync(force: true);
            return;
        }

        await _api.DeleteDeviceAsync(deviceId);
    }

    /// <summary>Changes the server has not accepted: warn before signing out.</summary>
    public Task<int> CountUnsyncedChangesAsync() => RunAsync(() => Task.FromResult(CountUnsent()));

    /// <summary>
    /// §5.5: removes this device and ends the sign-in on the server when it can, then deletes the keys and the cache. A step
    /// that fails does not stop the ones after it; its failure comes through at the end.
    /// </summary>
    /// <param name="force">Even with unsynced changes; without it they are an <see cref="SyncError.UnsyncedChanges"/>.</param>
    public Task SignOutAsync(bool force = false) => RunAsync(async () =>
    {
        if (!force && CountUnsent() is > 0 and var count)
        {
            throw new SyncException(SyncError.UnsyncedChanges) { Count = count };
        }

        List<Exception> failures = [];
        foreach (var step in (Func<Task>[])[LockAsync, () => _api.SignOutAsync(), DeleteKeysAsync, DeleteCacheAsync])
        {
            try
            {
                await step();
            }
            catch (Exception exception)
            {
                failures.Add(exception);
            }
        }

        (User, PendingSwitch) = (null, null);
        SetState(AccountState.SignedOut);
        if (failures.Count > 0)
        {
            ExceptionDispatchInfo.Throw(failures[0]);
        }

        Task DeleteKeysAsync()
        {
            _keyStore.DeleteAll();
            return Task.CompletedTask;
        }

        Task DeleteCacheAsync()
        {
            DeleteCache();
            return Task.CompletedTask;
        }
    });

    /// <summary>Stops everything and forgets the keys in memory. What is stored stays.</summary>
    public async ValueTask DisposeAsync()
    {
        _api.SignedOut -= OnSignInEnded;
        await RunAsync(async () =>
        {
            await LockAsync();
            _cache?.Dispose();
            _cache = null;
        });
    }

    internal Task<T> RunAsync<T>(Func<Task<T>> work) => Task.Run(async () =>
    {
        await _gate.WaitAsync();
        try
        {
            return await work();
        }
        finally
        {
            _gate.Release();
        }
    });

    private Task<bool> RunAsync(Func<Task> work) => RunAsync(async () =>
    {
        await work();
        return true;
    });

    private void Require(AccountState state)
    {
        if (State != state)
        {
            throw new SyncException(SyncError.InvalidState, $"{State}, not {state}");
        }
    }

    private void SetState(AccountState state)
    {
        State = state;
        StateChanged?.Invoke(this, state);
    }

    private (ObjectId UserId, ObjectId DeviceId) Binding() =>
        User is { DeviceId: { } deviceId } user ? (user.UserId, deviceId) : throw new SyncException(SyncError.NotSignedIn);

    /// <summary>
    /// Who signed in, and which device this is. The keys and the cache of another member are deleted, after a question when
    /// that loses changes; the same member keeps them, and the device id, so the server finds the device that already has a
    /// grant.
    /// </summary>
    /// <param name="confirmed">What the user agreed to delete.</param>
    private async Task EstablishAsync(AccountSwitch? confirmed = null)
    {
        var session = await _api.GetSessionAsync();
        var cache = OpenCache();
        var account = cache.GetAccount();
        (ObjectId UserId, ObjectId DeviceId)? stored = null;
        if (_keyStore.LoadAccountKey() is { } key)
        {
            key.AccountKey.Dispose();
            stored = (key.UserId, key.DeviceId);
        }

        if ((account?.Session.UserId ?? stored?.UserId) is { } owner && owner != session.UserId)
        {
            var change = new AccountSwitch(account?.Session.Email, account?.Session.WorkspaceName, cache.CountUnsent());
            if (change.UnsyncedChanges > 0 && change != confirmed)
            {
                PendingSwitch = change;
                SetState(AccountState.NeedsSwitchConfirmation);
                return;
            }

            _keyStore.DeleteAll();
            cache.Wipe();
            (stored, account, PendingSwitch) = (null, null, null);
        }
        else if (stored is { } other && other.UserId != session.UserId)
        {
            _keyStore.DeleteAll();
            stored = null;
        }

        if (session.DeviceId is null)
        {
            var hint = stored?.DeviceId ?? account?.Session.DeviceId;
            var device = await _api.BindDeviceAsync(new ApiBindDeviceRequest(_options.DeviceName, _options.AppVersion, hint));
            session = session with { DeviceId = device.Id };
        }

        cache.IsSignInUnchecked = false;
        User = session;
        await ResolveKeysAsync(session);
    }

    /// <summary>No keys yet: setup. The key is here, or a grant this device opens: unlock. Else: approval.</summary>
    private async Task ResolveKeysAsync(ApiSession user)
    {
        if (!user.HasKeys || await _api.GetKeyBundleAsync() is not { } bundle)
        {
            SetState(AccountState.NeedsKeySetup);
            return;
        }

        var deviceId = user.DeviceId!.Value;
        if (_keyStore.LoadAccountKey() is { } stored)
        {
            if (stored.UserId == user.UserId && stored.DeviceId == deviceId)
            {
                StoreAndUnlock(stored.AccountKey, bundle);
                return;
            }

            stored.AccountKey.Dispose();
        }

        var device = await _api.GetDeviceKeysAsync();
        using var deviceKey = LoadDeviceKey();
        if (device.Grant is not { } grant || deviceKey is null || device.PublicKey != Base64Url.Encode(deviceKey.PublicKey))
        {
            SetState(AccountState.NeedsDeviceApproval);
            return;
        }

        AccountKey accountKey;
        try
        {
            var opened = grant.ToCrypto();
            accountKey = DeviceGrant.Open(opened.Wrap, opened.ApproverPublicKey, deviceKey, deviceId);
        }
        catch (VaultCryptoException exception)
        {
            throw new SyncException(SyncError.KeysDoNotMatchAccount, innerException: exception);
        }

        StoreAndUnlock(accountKey, bundle);
    }

    /// <summary>Checks the key against the account (§4.5) before anything is stored. Takes over the key.</summary>
    private void StoreAndUnlock(AccountKey accountKey, ApiKeyBundle bundle)
    {
        var (userId, deviceId) = Binding();
        Unlock(
            accountKey, new AccountMeta(User! with { HasKeys = true }, bundle), OpenCache(),
            store: () => _keyStore.SaveAccountKey(new StoredAccountKey(userId, deviceId, accountKey)));
    }

    private void Unlock(AccountKey accountKey, AccountMeta account, SyncCache cache, Action? store = null)
    {
        IdentityKey identityKey;
        try
        {
            identityKey = accountKey.Verify(account.Bundle.ToCrypto(), account.Session.UserId);
        }
        catch (Exception exception) when (exception is VaultCryptoException or SyncException)
        {
            accountKey.Dispose();
            throw new SyncException(SyncError.KeysDoNotMatchAccount, innerException: exception);
        }

        var context = new AccountContext(account.Session.UserId, account.Session.DeviceId!.Value, accountKey, identityKey);
        try
        {
            store?.Invoke();
            cache.SaveAccount(account);
            Repository = new SyncedVaultRepository(context, _api, cache, _options.ListenAgainAfter);
        }
        catch
        {
            context.Dispose();
            throw;
        }

        _context = context;
        User = account.Session;
        SetState(AccountState.Ready);
        Repository.Start();
    }

    /// <summary>It holds one member at a time: <see cref="EstablishAsync"/> empties what another one left.</summary>
    private SyncCache OpenCache() => _cache ??= new SyncCache(_options.CacheDirectory);

    /// <summary>Also those of an older cache that does not open.</summary>
    private int CountUnsent()
    {
        try
        {
            return OpenCache().CountUnsent();
        }
        catch (SyncException exception) when (exception.Error is SyncError.CacheOutdated or SyncError.CacheUnreadable)
        {
            return exception.Count;
        }
    }

    private void DeleteCache()
    {
        _cache?.Wipe();
        _cache?.Dispose();
        _cache = null;
        if (_options.CacheDirectory is { } directory && Directory.Exists(directory))
        {
            SyncCache.DeleteFiles(directory);
        }
    }

    /// <summary>The key this PC pairs or recovers with. Kept, so a restart in the middle finds the same one.</summary>
    private IDeviceKey GetOrCreateDeviceKey()
    {
        if (LoadDeviceKey() is { } stored)
        {
            return stored;
        }

        var key = _keyStore.GenerateDeviceKey();
        _keyStore.SaveDeviceKey(key);
        return key;
    }

    /// <summary>
    /// <c>null</c> also for one that cannot be used any more, such as after the TPM was cleared: the account opens with a new
    /// one, by recovery key or approval.
    /// </summary>
    private IDeviceKey? LoadDeviceKey()
    {
        try
        {
            return _keyStore.LoadDeviceKey();
        }
        catch (Exception exception)
        {
            Trace.TraceError($"The device key cannot be used: {exception.GetType().Name}");
            return null;
        }
    }

    /// <summary>The keys leave memory once the repository no longer uses them.</summary>
    private async Task LockAsync()
    {
        if (Repository is { } repository)
        {
            Repository = null;
            await repository.DisposeAsync();
        }

        _context?.Dispose();
        _context = null;
        DropSetup();
    }

    private void DropSetup()
    {
        _setup?.Dispose();
        _setup = null;
    }

    /// <summary>
    /// Copera refused the refresh token: the app was revoked, or the device removed elsewhere. The keys and the cache stay.
    /// </summary>
    private void OnSignInEnded(object? sender, EventArgs e) => _ = RunAsync(async () =>
    {
        if (!_api.IsSignedIn && State != AccountState.SignedOut)
        {
            await LockAsync();
            PendingSwitch = null;
            SetState(AccountState.SignedOut);
        }
    });

    private sealed record PendingSetup(AccountSetup Keys, IDeviceKey DeviceKey, IReadOnlyList<int> Groups) : IDisposable
    {
        public void Dispose()
        {
            Keys.AccountKey.Dispose();
            Keys.RecoveryKey.Dispose();
            Keys.IdentityKey.Dispose();
            DeviceKey.Dispose();
        }
    }
}
