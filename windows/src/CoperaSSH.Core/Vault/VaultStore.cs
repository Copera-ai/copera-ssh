using System.Collections.Immutable;
using CoperaSSH.Crypto;

namespace CoperaSSH.Core;

/// <summary>Save indicator of a details panel: a spinner while saving, a check once saved.</summary>
public enum SaveStatus
{
    Idle,
    Saving,
    Saved,
}

/// <summary>
/// The UI's view of an <see cref="IVaultRepository"/>: the vault list, the current vault's snapshot, and debounced auto-save
/// with optimistic updates (the card changes while typing). A change from elsewhere reloads the snapshot and re-applies the
/// pending edits on top, so typing is never undone.
/// </summary>
/// <remarks>
/// Create and use it on the UI thread: every continuation comes back to the <see cref="SynchronizationContext"/> it was
/// created on, which is what makes the state safe without locks.
/// </remarks>
public sealed class VaultStore : ObservableObject, IDisposable
{
    private readonly IVaultRepository _repository;
    private readonly SynchronizationContext _context;
    private readonly Dictionary<ItemId, VaultItem> _pending = [];
    private readonly Dictionary<ItemId, CancellationTokenSource> _timers = [];
    private IReadOnlyList<Vault> _vaults = [];
    private VaultSnapshot _snapshot;
    private ImmutableDictionary<ItemId, SaveStatus> _saveStatus = ImmutableDictionary<ItemId, SaveStatus>.Empty;
    private string? _lastError;
    private bool _listening;

    /// <param name="placeholder">Shown until <see cref="StartAsync"/> loads the real vault.</param>
    public VaultStore(IVaultRepository repository, Vault placeholder)
    {
        _repository = repository;
        _context = SynchronizationContext.Current ?? throw new InvalidOperationException("VaultStore needs a UI thread");
        _snapshot = VaultSnapshot.Empty(placeholder);
    }

    public IReadOnlyList<Vault> Vaults
    {
        get => _vaults;
        private set => SetProperty(ref _vaults, value);
    }

    public VaultSnapshot Snapshot
    {
        get => _snapshot;
        private set => SetProperty(ref _snapshot, value);
    }

    public ObjectId CurrentVaultId => Snapshot.Vault.Id;

    /// <summary>One entry per item edited in this session.</summary>
    public ImmutableDictionary<ItemId, SaveStatus> SaveStatuses
    {
        get => _saveStatus;
        private set => SetProperty(ref _saveStatus, value);
    }

    /// <summary>The last failure, in words for the user. The UI clears it once shown.</summary>
    public string? LastError
    {
        get => _lastError;
        set => SetProperty(ref _lastError, value);
    }

    /// <summary>How long typing must pause before an edit is saved.</summary>
    public TimeSpan SaveDelay { get; set; } = TimeSpan.FromMilliseconds(450);

    /// <summary>Loads the vault list, selects a vault (the personal one by default) and starts listening.</summary>
    public async Task StartAsync(ObjectId? selecting = null)
    {
        Vaults = await _repository.GetVaultsAsync();
        var initial = selecting ?? Vaults.OrderBy(vault => vault.Kind != VaultKind.Personal).FirstOrDefault()?.Id;
        if (initial is { } vaultId)
        {
            await SwitchVaultAsync(vaultId);
        }

        if (!_listening)
        {
            _listening = true;
            _repository.Changed += OnRepositoryChanged;
        }
    }

    public async Task SwitchVaultAsync(ObjectId vaultId)
    {
        await FlushAsync();
        try
        {
            Snapshot = await _repository.GetSnapshotAsync(vaultId);
        }
        catch (Exception exception)
        {
            LastError = exception.Message;
        }
    }

    public async Task ReloadAsync()
    {
        Vaults = await _repository.GetVaultsAsync();
        var vaultId = CurrentVaultId;
        VaultSnapshot fresh;
        try
        {
            fresh = await _repository.GetSnapshotAsync(vaultId);
        }
        catch (VaultRepositoryException)
        {
            return; // The vault is gone: keep showing the last state until the UI picks another.
        }

        // The user may have switched vaults meanwhile.
        if (vaultId == CurrentVaultId)
        {
            Snapshot = _pending.Values.Where(item => item.VaultId == vaultId).Aggregate(fresh, (snapshot, item) => snapshot.Put(item));
        }
    }

    /// <summary>Applies an edit now and saves it after <see cref="SaveDelay"/> (auto-save while typing).</summary>
    public void Update(VaultItem item)
    {
        ArgumentNullException.ThrowIfNull(item);
        if (item.VaultId != CurrentVaultId)
        {
            return;
        }

        if (item is HostGroup group && Snapshot.WouldCreateCycle(group.Id, group.ParentId))
        {
            LastError = new VaultRepositoryException(VaultRepositoryError.Cycle).Message;
            return;
        }

        Stage(item);
        var timer = new CancellationTokenSource();
        _timers[item.Id] = timer;
        _ = CommitLaterAsync(item.Id, timer.Token);
    }

    /// <summary>Saves immediately (create, picker choices).</summary>
    public async Task SaveAsync(VaultItem item)
    {
        ArgumentNullException.ThrowIfNull(item);
        Stage(item);
        await CommitAsync(item.Id);
    }

    /// <summary>Saves every pending edit now. Call it before the app closes.</summary>
    public async Task FlushAsync()
    {
        foreach (var id in _pending.Keys.ToList())
        {
            await CommitAsync(id);
        }
    }

    public async Task RemoveAsync(IReadOnlyList<ItemId> ids)
    {
        ArgumentNullException.ThrowIfNull(ids);
        foreach (var id in ids)
        {
            _pending.Remove(id);
            StopTimer(id);
        }

        await PerformAsync(() => _repository.RemoveAsync(ids, CurrentVaultId));
    }

    /// <summary>Saves a copy with a new id. Returns that id, or <c>null</c> when the item is gone or could not be saved.</summary>
    public async Task<ItemId?> DuplicateAsync(ItemId id)
    {
        await FlushAsync();
        if (Snapshot.Items.GetValueOrDefault(id) is not { } item)
        {
            return null;
        }

        var copy = item with { Id = ItemId.NewId(), Metadata = ItemMetadata.Now() };
        return await PerformAsync(() => _repository.SaveAsync(copy)) ? copy.Id : null;
    }

    public async Task TransferAsync(IReadOnlyList<ItemId> ids, ObjectId destination, TransferMode mode, KeyReferencePolicy keys)
    {
        await FlushAsync();
        var request = new TransferRequest(ids, CurrentVaultId, destination, mode) { Keys = keys };
        await PerformAsync(() => _repository.TransferAsync(request));
    }

    public Task AddTagAsync(string tag) => PerformAsync(() => _repository.AddTagAsync(tag, CurrentVaultId));

    public async Task RenameTagAsync(string tag, string newName)
    {
        await FlushAsync();
        await PerformAsync(() => _repository.RenameTagAsync(tag, newName, CurrentVaultId));
    }

    public async Task DeleteTagAsync(string tag)
    {
        await FlushAsync();
        await PerformAsync(() => _repository.DeleteTagAsync(tag, CurrentVaultId));
    }

    /// <summary>
    /// True when a transfer of these items with <see cref="KeyReferencePolicy.CopyKeys"/> would copy a key, so the UI asks.
    /// </summary>
    public bool ReferencesKeys(IReadOnlyList<ItemId> ids)
    {
        ArgumentNullException.ThrowIfNull(ids);
        bool AnyKey(IEnumerable<ConnectionItem> items) => items.Any(item => Snapshot.HasKey(item.KeyId));
        return ids.Any(id => Snapshot.Items.GetValueOrDefault(id) switch
        {
            Host host => AnyKey([host, .. ConfigResolver.Ancestors(host.ParentId, Snapshot)]),
            HostGroup group => AnyKey(ConfigResolver.Ancestors(id, Snapshot)) || AnyKey(Snapshot.HostsBelow(id))
                || AnyKey(Snapshot.Subtree(id).Select(child => Snapshot.Find<HostGroup>(child)).OfType<HostGroup>()),
            _ => false,
        });
    }

    /// <summary>Stops listening and drops the edits still waiting; <see cref="FlushAsync"/> first to keep them.</summary>
    public void Dispose()
    {
        _repository.Changed -= OnRepositoryChanged;
        foreach (var id in _timers.Keys.ToList())
        {
            StopTimer(id);
        }
    }

    private void OnRepositoryChanged(object? sender, VaultChangedEventArgs change) => _context.Post(
        _ =>
        {
            if (change.VaultId is null || change.VaultId == CurrentVaultId)
            {
                _ = ReportFailureAsync(ReloadAsync);
            }
        },
        null);

    /// <summary>Shows an edit at once and marks it as waiting to be saved.</summary>
    private void Stage(VaultItem item)
    {
        StopTimer(item.Id);
        _pending[item.Id] = item;
        SaveStatuses = SaveStatuses.SetItem(item.Id, SaveStatus.Saving);
        if (item.VaultId == CurrentVaultId)
        {
            Snapshot = Snapshot.Put(item);
        }
    }

    private async Task CommitLaterAsync(ItemId id, CancellationToken cancellationToken)
    {
        try
        {
            await Task.Delay(SaveDelay, cancellationToken);
        }
        catch (OperationCanceledException)
        {
            return;
        }

        await CommitAsync(id);
    }

    private async Task CommitAsync(ItemId id)
    {
        StopTimer(id);
        if (!_pending.TryGetValue(id, out var item))
        {
            return;
        }

        Exception? failure = null;
        try
        {
            await _repository.SaveAsync(item);
        }
        catch (Exception exception)
        {
            failure = exception;
            LastError = exception.Message;
        }

        // A newer edit typed during the save has its own timer and stays pending.
        if (ReferenceEquals(_pending.GetValueOrDefault(id), item))
        {
            _pending.Remove(id);
            SaveStatuses = SaveStatuses.SetItem(id, failure is null ? SaveStatus.Saved : SaveStatus.Idle);
        }

        if (failure is not null)
        {
            await ReportFailureAsync(ReloadAsync);
        }
    }

    private async Task<bool> PerformAsync(Func<Task> work)
    {
        var succeeded = await ReportFailureAsync(work);
        await ReportFailureAsync(ReloadAsync);
        return succeeded;
    }

    /// <summary>The boundary of the UI: whatever a repository throws is shown, never lost and never a crash.</summary>
    private async Task<bool> ReportFailureAsync(Func<Task> work)
    {
        try
        {
            await work();
            return true;
        }
        catch (Exception exception)
        {
            LastError = exception.Message;
            return false;
        }
    }

    private void StopTimer(ItemId id)
    {
        if (_timers.Remove(id, out var timer))
        {
            timer.Cancel();
            timer.Dispose();
        }
    }
}
