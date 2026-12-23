using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

/// <summary>Items of a vault whose current version does not open on this PC.</summary>
public sealed record UnreadableItems(Vault Vault, IReadOnlyList<UnreadableItem> Items);

// What waits for a decision: changes the server does not take, and items that do not open (docs/E2E-vaults.md §9.3).
public sealed partial class SharingModel
{
    private IReadOnlyList<OrphanedChanges> _held = [];
    private IReadOnlyList<UnreadableItems> _unreadable = [];
    private Task _readingHeld = Task.CompletedTask;
    private bool _readsHeldAgain;

    public IReadOnlyList<OrphanedChanges> Held
    {
        get => _held;
        private set => SetProperty(ref _held, value);
    }

    public IReadOnlyList<UnreadableItems> Unreadable
    {
        get => _unreadable;
        private set => SetProperty(ref _unreadable, value);
    }

    public bool NeedsAttention => Held.Count > 0 || Unreadable.Count > 0;

    /// <summary>One line for the sidebar. A vault that is synced does not hide what waits for a decision elsewhere.</summary>
    public string DescribeSync(ObjectId vaultId)
    {
        var isSynced = _main.Account.StatusOf(vaultId) is { } status && AccountText.Describe(status) is null;
        return isSynced && CountWaiting() is > 0 and var count
            ? $"Synced, {count} {(count == 1 ? "needs" : "need")} attention"
            : _main.Account.Describe(vaultId);
    }

    /// <summary>Why the server did not take the items of a move; <c>null</c> when nothing of them was refused.</summary>
    public string? RefusalOf(MoveProblem problem)
    {
        ArgumentNullException.ThrowIfNull(problem);
        var reasons = Held.SelectMany(held => held.Changes).Where(change => problem.Names.Contains(SharingText.TitleOf(change.Item)))
            .Select(SharingText.Describe).Distinct().ToList();
        return reasons.Count == 0 ? null : string.Join(", ", reasons) + ".";
    }

    /// <summary>Where the changes of a vault can be copied to.</summary>
    public IReadOnlyList<Vault> DestinationsFor(OrphanedChanges held) =>
        [.. _main.Store.Vaults.Where(vault => vault.Id != held.Vault.Id && _main.Account.StatusOf(vault.Id) is { IsReadOnly: false })];

    /// <param name="held">The changes.</param>
    /// <param name="replace">Those that may take the place of a newer version.</param>
    /// <remarks>Of several changes of one item only the first goes; then this says that the others are still in the list.</remarks>
    public async Task SendAsync(OrphanedChanges held, IReadOnlyCollection<OrphanId> replace)
    {
        ArgumentNullException.ThrowIfNull(held);
        await DecideAsync(repository => repository.SendOrphanedChangesAsync(held.Vault.Id, replace));
        var left = Held.Where(now => now.Vault.Id == held.Vault.Id).SelectMany(now => now.Changes).ToList();
        if (Error is null && left.Count < held.Changes.Count && SharingText.RepeatedItems(held).Any(id => left.Any(change => change.Item?.Id == id)))
        {
            _main.Account.Notice = "One change of each item was sent. The others are still in the list: look at them again before you send them.";
        }
    }

    public Task CopyAsync(OrphanedChanges held, Vault destination)
    {
        ArgumentNullException.ThrowIfNull(held);
        ArgumentNullException.ThrowIfNull(destination);
        return DecideAsync(repository => repository.CopyOrphanedChangesAsync(held.Vault.Id, destination.Id, IdsOf(held)));
    }

    /// <param name="held">The changes.</param>
    /// <param name="change">One of them; <c>null</c> is all.</param>
    public async Task DiscardAsync(OrphanedChanges held, OrphanedChange? change = null)
    {
        ArgumentNullException.ThrowIfNull(held);
        var what = change is null ? AccountText.Count(held.Changes.Count, "change") : $"The change to “{SharingText.TitleOf(change.Item)}”";
        var request = new ConfirmRequest(
            change is null ? "Discard the changes?" : "Discard the change?",
            $"{what} for {held.Vault.Name} will be deleted from this PC. This cannot be undone.", "Discard")
        { IsDestructive = true };
        if (await DialogsOf(_main).AskAsync(request) == DialogChoice.Primary)
        {
            await DecideAsync(repository => repository.DiscardOrphanedChangesAsync(held.Vault.Id, change is null ? IdsOf(held) : [change.Id]));
        }
    }

    /// <summary>Those the user has seen: one that was refused since then goes on waiting.</summary>
    private static IReadOnlyCollection<OrphanId> IdsOf(OrphanedChanges held) => [.. held.Changes.Select(change => change.Id)];

    /// <summary>Puts back the last version this PC could read, for everyone: asks first.</summary>
    public async Task RestoreAsync(UnreadableItems items, UnreadableItem item)
    {
        ArgumentNullException.ThrowIfNull(items);
        ArgumentNullException.ThrowIfNull(item);
        var request = new ConfirmRequest(
            "Restore the last readable version?",
            $"“{SharingText.TitleOf(item.LastReadable)}” replaces the version in {items.Vault.Name} that this PC can't read, for everyone in the vault. "
            + "This cannot be undone.", "Restore")
        { IsDestructive = true };
        if (await DialogsOf(_main).AskAsync(request) == DialogChoice.Primary)
        {
            await DecideAsync(repository => repository.RestoreUnreadableItemsAsync(items.Vault.Id, [item.Id]));
        }
    }

    public async Task DeleteAsync(UnreadableItems items, UnreadableItem item)
    {
        ArgumentNullException.ThrowIfNull(items);
        ArgumentNullException.ThrowIfNull(item);
        var request = new ConfirmRequest(
            "Delete the item?",
            $"“{SharingText.TitleOf(item.LastReadable)}” is deleted from {items.Vault.Name} for everyone, although another device may still be able to "
            + "read it. This cannot be undone.", "Delete")
        { IsDestructive = true };
        if (await DialogsOf(_main).AskAsync(request) == DialogChoice.Primary)
        {
            await DecideAsync(repository => repository.DeleteUnreadableItemsAsync(items.Vault.Id, [item.Id]));
        }
    }

    /// <summary>An item that did not move is often also a refused change: it counts once.</summary>
    private int CountWaiting()
    {
        var titles = Held.SelectMany(held => held.Changes).Select(change => SharingText.TitleOf(change.Item)).ToHashSet();
        var moving = _main.Account.MoveProblem switch
        {
            null => 0,
            { Names.Count: 0 } => 1,
            { Names: var names } => names.Count(name => !titles.Contains(name)),
        };
        return Held.Sum(held => held.Changes.Count) + Unreadable.Sum(items => items.Items.Count) + moving;
    }

    private Task DecideAsync(Func<SyncedVaultRepository, Task> work) => RunAsync(async repository =>
    {
        try
        {
            await work(repository);
        }
        finally
        {
            await ReadHeldAsync();
        }
    });

    private void OnStatusChanged(object? sender, EventArgs e)
    {
        Changed?.Invoke(this, EventArgs.Empty);
        Follow(ReadHeldAsync());
        if (!_main.Account.IsReady)
        {
            Verification?.Dispose();
            (Verification, Requests, _requestsOf, StoppedMove) = (null, [], null, null);
        }
        else if (_requestsOf != Repository)
        {
            Follow(ReadVerificationsAsync()); // Those made while the app was closed.
        }
    }

    /// <summary>One reading at a time: a sync changes the status many times. Ends when the lists are what is stored now.</summary>
    internal Task ReadHeldAsync()
    {
        if (!_readingHeld.IsCompleted)
        {
            _readsHeldAgain = true;
            return _readingHeld;
        }

        return _readingHeld = ReadAsync();

        async Task ReadAsync()
        {
            do
            {
                _readsHeldAgain = false;
                IReadOnlyList<OrphanedChanges> held = [];
                List<UnreadableItems> unreadable = [];
                if (Repository is { } repository)
                {
                    held = await repository.GetOrphanedChangesAsync();
                    foreach (var vault in _main.Store.Vaults.Where(vault => repository.GetStatus(vault.Id) is { UnreadableItems: > 0 }).ToList())
                    {
                        unreadable.Add(new UnreadableItems(vault, await repository.GetUnreadableItemsAsync(vault.Id)));
                    }
                }

                (Held, Unreadable) = (held, unreadable);
                RaisePropertyChanged(nameof(NeedsAttention));
            }
            while (_readsHeldAgain);
        }
    }
}
