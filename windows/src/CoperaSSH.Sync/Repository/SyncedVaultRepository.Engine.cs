using System.Diagnostics;
using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

// The rounds: when they run, what one does, and what a failure means.
public sealed partial class SyncedVaultRepository
{
    /// <summary>The events say when to sync; this is for what they missed.</summary>
    private static readonly TimeSpan RefreshInterval = TimeSpan.FromSeconds(30);

    private static readonly TimeSpan MaxBackoff = TimeSpan.FromSeconds(60);

    /// <summary>For a <c>Retry-After</c> of zero, or a date that has passed.</summary>
    private static readonly TimeSpan MinRetryAfter = TimeSpan.FromSeconds(1);

    /// <summary>A round may ask for another one. This many in a row, and the rest waits for the next event or the timer.</summary>
    private const int MaxPasses = 4;

    private readonly SemaphoreSlim _network = new(1, 1);
    private readonly SemaphoreSlim _wake = new(0, 1);
    private readonly CancellationTokenSource _stop = new();
    private readonly HashSet<ObjectId> _dirty = [];
    private Task _background = Task.CompletedTask;
    private DateTimeOffset _notBefore;

    /// <summary><c>Retry-After</c>: unlike our own backoff, a new connection does not shorten it.</summary>
    private bool _wasToldToWait;
    private int _failures;
    private bool _wantsRefresh;
    private bool _wantsPush;
    private bool _stopped;

    /// <summary>A full sync now, whatever the backoff says; returns when it is done. A failure shows in the statuses.</summary>
    public async Task SyncNowAsync()
    {
        lock (_state)
        {
            _notBefore = default;
            _wantsRefresh = true;
        }

        await ExclusiveAsync(RunPassesAsync);
    }

    /// <summary>Listens to the events and keeps the vaults in sync until <see cref="DisposeAsync"/>.</summary>
    internal void Start()
    {
        RequestSync(refresh: true);
        _background = Task.WhenAll(Task.Run(() => ListenAsync(_stop.Token)), Task.Run(() => SyncForeverAsync(_stop.Token)));
    }

    /// <summary>
    /// The session does it when the account locks. Returns when nothing uses the keys or the cache any more; the plaintext and
    /// the vault keys are gone, and every call from now on is refused.
    /// </summary>
    public async ValueTask DisposeAsync()
    {
        await _stop.CancelAsync();
        try
        {
            await _background;
        }
        catch (Exception exception)
        {
            // Whatever ended it, the keys must still leave memory, and the sign-out that waits for this must go on.
            Trace.TraceError($"The background sync failed: {exception.GetType().Name}");
        }

        await _network.WaitAsync();
        lock (_state)
        {
            _stopped = true;
            foreach (var vault in _vaults.Values)
            {
                vault.Dispose();
            }

            _vaults.Clear();
        }

        _events.Writer.TryComplete();
        _network.Release();
    }

    /// <summary>One network operation at a time, off the caller's thread.</summary>
    private Task<T> ExclusiveAsync<T>(Func<CancellationToken, Task<T>> work) => Task.Run(async () =>
    {
        try
        {
            await _network.WaitAsync(_stop.Token);
        }
        catch (OperationCanceledException exception)
        {
            throw new SyncException(SyncError.Locked, innerException: exception);
        }

        try
        {
            return await work(_stop.Token);
        }
        finally
        {
            _network.Release();
        }
    });

    internal Task<bool> ExclusiveAsync(Func<CancellationToken, Task> work) => ExclusiveAsync(async cancellationToken =>
    {
        await work(cancellationToken);
        return true;
    });

    private void RequestSync(bool refresh = false, ObjectId? pull = null)
    {
        lock (_state)
        {
            _wantsPush = true;
            _wantsRefresh |= refresh;
            if (pull is { } vaultId)
            {
                _dirty.Add(vaultId);
            }

            if (_wake.CurrentCount == 0)
            {
                _wake.Release();
            }
        }
    }

    private async Task SyncForeverAsync(CancellationToken cancellationToken)
    {
        var refreshAt = DateTimeOffset.UtcNow + RefreshInterval;
        while (!cancellationToken.IsCancellationRequested)
        {
            try
            {
                var wait = refreshAt - DateTimeOffset.UtcNow;
                if (!await _wake.WaitAsync(wait > TimeSpan.Zero ? wait : TimeSpan.Zero, cancellationToken))
                {
                    refreshAt = DateTimeOffset.UtcNow + RefreshInterval;
                    RequestSync(refresh: true);
                    continue;
                }

                if (await ExclusiveAsync(RunWhenAllowedAsync) is { } retryAt && retryAt < refreshAt)
                {
                    refreshAt = retryAt; // What was asked stays asked.
                }
            }
            catch (Exception exception) when (!cancellationToken.IsCancellationRequested)
            {
                // The cache did not take what a failure had to say. The timer brings the next round.
                Trace.TraceError($"A sync round failed: {exception.GetType().Name}");
            }
            catch (Exception)
            {
                return; // Stopped.
            }
        }
    }

    /// <summary>
    /// A round, unless a failure said to wait. Returns when to try again, if it is needed. That time may have passed by then:
    /// the caller must not compare it with the clock and drop it.
    /// </summary>
    private async Task<DateTimeOffset?> RunWhenAllowedAsync(CancellationToken cancellationToken)
    {
        // Read once it is this round's turn: the one before it may have failed.
        DateTimeOffset allowedAt;
        lock (_state)
        {
            allowedAt = _notBefore;
        }

        if (allowedAt > DateTimeOffset.UtcNow)
        {
            return allowedAt;
        }

        await RunPassesAsync(cancellationToken);
        lock (_state)
        {
            return _notBefore != allowedAt ? _notBefore : null;
        }
    }

    /// <summary>Until it is stopped, or the sign-in is over. No failure ends it: the vaults would go on without news.</summary>
    private async Task ListenAsync(CancellationToken cancellationToken)
    {
        while (true)
        {
            try
            {
                await foreach (var syncEvent in _api.GetEventsAsync(cancellationToken))
                {
                    Handle(syncEvent);
                }

                return;
            }
            catch (Exception exception) when (!cancellationToken.IsCancellationRequested)
            {
                Trace.TraceError($"The event stream failed: {exception.GetType().Name}");
            }
            catch (Exception)
            {
                return; // Stopped.
            }

            try
            {
                await Task.Delay(_listenAgainAfter, cancellationToken);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    private void Handle(SyncEvent syncEvent)
    {
        switch (syncEvent)
        {
            case SyncEvent.Connected:
                lock (_state)
                {
                    if (!_wasToldToWait)
                    {
                        _notBefore = default;
                    }

                    _failures = 0;
                }

                RequestSync(refresh: true);
                break;
            case SyncEvent.VaultChanged change:
                bool isKnown;
                lock (_state)
                {
                    isKnown = _vaults.TryGetValue(change.VaultId, out var vault);
                    if (vault?.Cursor >= change.ChangeSeq)
                    {
                        return;
                    }
                }

                RequestSync(refresh: !isKnown, pull: change.VaultId);
                break;
            case SyncEvent.MembershipChanged change:
                // Whatever the reason: a new grant of mine, someone to grant, or a rotation to do.
                Raise(new SyncNotification.Membership(change.VaultId));
                if (change.Reason == ApiMembershipReason.OwnerChanged)
                {
                    Raise(new SyncNotification.OwnerChanged(change.VaultId, change.UserId));
                }

                RequestSync(refresh: true);
                break;
            case SyncEvent.VerificationChanged change:
                Raise(new SyncNotification.Verification(change.Id, change.VaultId, change.Status, change.Round));
                if (change.Status == ApiVerificationStatus.Completed)
                {
                    RequestSync(refresh: true);
                }

                break;
            case SyncEvent.PairingChanged change:
                Raise(new SyncNotification.Pairing(change.Request));
                break;
        }
    }

    /// <summary>Does everything asked for so far. Needs the network gate. Never fails, except when stopping.</summary>
    private async Task RunPassesAsync(CancellationToken cancellationToken)
    {
        for (var pass = 0; pass < MaxPasses; pass++)
        {
            bool refresh;
            List<ObjectId> dirty;
            lock (_state)
            {
                if (!_wantsRefresh && !_wantsPush && _dirty.Count == 0)
                {
                    return;
                }

                (refresh, dirty) = (_wantsRefresh, [.. _dirty]);
                (_wantsRefresh, _wantsPush) = (false, false);
                _dirty.Clear();
            }

            try
            {
                await RunPassAsync(refresh, dirty, cancellationToken);
            }
            catch (Exception exception) when (!cancellationToken.IsCancellationRequested)
            {
                HandleFailure(exception);
                return;
            }
        }
    }

    private async Task RunPassAsync(bool refresh, IReadOnlyCollection<ObjectId> dirty, CancellationToken cancellationToken)
    {
        if (refresh)
        {
            await RefreshVaultsAsync(cancellationToken);
            await SettleRecoveryKeyAsync(cancellationToken);
        }

        foreach (var vault in ActiveVaults().Where(vault => refresh || dirty.Contains(vault.Id)))
        {
            await PullAsync(vault, cancellationToken);
        }

        await PushOutboxAsync(cancellationToken);
        await RotatePendingVaultsAsync(cancellationToken);
        await GrantPendingMembersAsync(cancellationToken);
        foreach (var vault in ActiveVaults().Where(vault => vault.Phase.Kind is VaultPhaseKind.Syncing or VaultPhaseKind.Offline))
        {
            SetPhase(vault, VaultPhase.Synced);
        }

        lock (_state)
        {
            _failures = 0;
        }
    }

    /// <summary>In a fixed order; a copy, because a round adds and removes vaults.</summary>
    private List<VaultRuntime> ActiveVaults()
    {
        lock (_state)
        {
            return [.. _vaults.Values.Where(vault => !vault.IsRemoved).OrderBy(vault => vault.Id)];
        }
    }

    private void HandleFailure(Exception exception)
    {
        // The sign-in is over: the session hears it from the API client and stops this repository.
        if (exception is ApiClientException { Error: ApiClientError.NotSignedIn })
        {
            return;
        }

        lock (_state)
        {
            RequestSync(refresh: true); // Also after "Sync now", so that the rounds in the background try it again in time.
            _failures++;
            var backoff = TimeSpan.FromSeconds(Math.Min(MaxBackoff.TotalSeconds, Math.Pow(2, Math.Min(_failures, 10))));
            var retryAfter = (exception as ApiException)?.RetryAfter;
            _wasToldToWait = retryAfter is not null;
            _notBefore = DateTimeOffset.UtcNow + (retryAfter < MinRetryAfter ? MinRetryAfter : retryAfter ?? backoff);
        }

        if (exception is ApiException)
        {
            return; // The server answered: this is not "offline".
        }

        var phase = exception switch
        {
            ApiClientException { Error: ApiClientError.Transport } or SignInException => VaultPhase.Offline,
            ApiClientException or SyncException => VaultPhase.Error(exception.Message),
            _ => VaultPhase.Error("Something went wrong while syncing. It will be tried again."),
        };
        foreach (var vault in ActiveVaults().Where(vault => !vault.Phase.IsBlocked && vault.Phase.Kind != VaultPhaseKind.WaitingForKey))
        {
            SetPhase(vault, phase);
        }
    }

    /// <summary><c>GET /vaults</c>: opens new grants, and marks the vaults that are no longer listed as removed.</summary>
    private async Task RefreshVaultsAsync(CancellationToken cancellationToken, bool createPersonal = true)
    {
        var list = await _api.GetVaultsAsync(cancellationToken);
        foreach (var (position, info) in list.Index())
        {
            await UpdateVaultAsync(info, position, cancellationToken);
        }

        var listed = list.Select(info => info.Id).ToHashSet();
        foreach (var vault in ActiveVaults().Where(vault => !listed.Contains(vault.Id)))
        {
            MarkRemoved(vault);
        }

        // docs/E2E.md §4.3 step 6. Here and not in the setup, so an interrupted one repairs itself.
        if (createPersonal && !list.Any(info => info.Kind == ApiVaultKind.Personal && info.OwnerId == _context.UserId))
        {
            await CreatePersonalVaultAsync(cancellationToken);
            await RefreshVaultsAsync(cancellationToken, createPersonal: false);
        }
    }

    /// <summary>Applies one vault of the server, new or known. Its grant is opened when it changed.</summary>
    private async Task UpdateVaultAsync(ApiVault info, int? position, CancellationToken cancellationToken)
    {
        VaultRuntime? known;
        lock (_state)
        {
            known = _vaults.GetValueOrDefault(info.Id);
        }

        var opens = known is null or { IsRemoved: true } || known.Info.Me.Grant != info.Me.Grant || known.Info.Me.State != info.Me.State || known.Phase.IsBlocked
            || known.CurrentKey is null || known.LocalMaxKeyVersion != info.Me.Grant?.KeyVersion;
        var blocked = opens ? await FindGrantProblemAsync(info, cancellationToken) : null;
        lock (_state)
        {
            // The key version accepted for this vault id holds in a new membership too (§6.4).
            var vault = known ?? new VaultRuntime(info, position ?? 0) { LocalMaxKeyVersion = _cache.GetHighestKeyVersion(info.Id) };
            var isBack = vault.IsRemoved;
            if (isBack)
            {
                // Its items are pulled again. The changes kept from before stay, with the keys that open them (§9.3).
                (vault.IsRemoved, vault.Cursor, vault.Phase) = (false, 0, VaultPhase.Syncing);
            }
            var (phase, model) = (vault.Phase, vault.Snapshot.Vault);
            vault.Info = info;
            vault.Position = position ?? vault.Position;
            vault.Snapshot = vault.Snapshot with { Vault = info.ToModel() };
            _vaults[info.Id] = vault;
            if (opens)
            {
                AcceptGrant(vault, blocked);
            }

            Persist(vault);
            RebuildIfNeeded(vault);
            if (known is null || isBack || model != vault.Snapshot.Vault)
            {
                RaiseChanged(null);
            }

            if (known is null || isBack || phase != vault.Phase)
            {
                Raise(new SyncNotification.StatusChanged(vault.Id));
            }
        }
    }

    /// <summary>
    /// Drops the plaintext and the cached items. The keys stay only for changes that were not sent, so they can still be read.
    /// </summary>
    private void MarkRemoved(VaultRuntime vault)
    {
        lock (_state)
        {
            var isKept = false;
            HashSet<VaultRuntime> changed = [];
            _cache.InTransaction(() =>
            {
                _cache.KeepMoved(vault.Id);
                changed = StopMoves(_cache.GetMovesWaitingFor(vault.Id));
                isKept = _cache.CloseVault(RecordOf(vault) with { Removed = true, Cursor = 0 });
            });
            (vault.IsRemoved, vault.Cursor) = (true, 0);
            RebuildSnapshot(vault);
            ShowStored(changed);
            if (!isKept)
            {
                _vaults.Remove(vault.Id);
                vault.Dispose();
                RaiseChanged(null);
                return;
            }
        }

        RaiseChanged(null);
        Raise(new SyncNotification.StatusChanged(vault.Id));
    }

    private async Task CreatePersonalVaultAsync(CancellationToken cancellationToken)
    {
        try
        {
            await CreateVaultAsync("Personal", ApiVaultKind.Personal, cancellationToken);
        }
        catch (ApiException exception) when (exception.Code == ApiErrorCode.PersonalVaultExists)
        {
            // Another device was faster: it is in the next list.
        }
    }

    private async Task<ApiVault> CreateVaultAsync(string name, ApiVaultKind kind, CancellationToken cancellationToken)
    {
        var (vaultId, key, grant) = VaultSetup.Create(_context.IdentityKey, _context.UserId);
        key.Dispose(); // Read again from the grant, like every other key.
        return await _api.CreateVaultAsync(new ApiCreateVaultRequest(vaultId, name, kind, grant.ToApi()), _context.Proof, cancellationToken);
    }
}
