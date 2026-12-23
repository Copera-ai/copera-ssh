using CoperaSSH.Crypto;

namespace CoperaSSH.Core.Tests;

/// <summary>What the user does while the repository is still answering.</summary>
public class VaultStoreRaceTests
{
    private readonly Vault _personal = VaultBuilder.NewVault();
    private readonly Vault _shared = VaultBuilder.NewVault("Vault Shared", VaultKind.Shared);

    [Fact]
    public void A_reload_that_ends_after_switching_vaults_does_not_bring_the_old_one_back() => UiThread.Run(async () =>
    {
        var repository = new SlowRepository(_personal, _shared);
        using var store = new VaultStore(repository, _personal);
        await store.StartAsync(_personal.Id);
        var gate = repository.HoldSnapshots(_personal.Id);
        var reload = store.ReloadAsync();
        await gate.Reached.Task;
        await store.SwitchVaultAsync(_shared.Id);
        gate.Release.SetResult();
        await reload;
        Assert.Equal(_shared.Id, store.CurrentVaultId);
    });

    [Fact]
    public void A_save_that_fails_keeps_the_newer_edit() => UiThread.Run(async () =>
    {
        var repository = new SlowRepository(_personal, _shared);
        using var store = new VaultStore(repository, _personal) { SaveDelay = TimeSpan.FromMinutes(1) };
        await store.StartAsync(_personal.Id);
        var host = new Host { VaultId = _personal.Id, Address = "web.example.com", Label = "First" };
        var gate = repository.FailNextSave();
        var save = store.SaveAsync(host);
        await gate.Reached.Task;
        store.Update(host with { Label = "Newer" });
        gate.Release.SetResult();
        await save;
        Assert.Equal("Disk full.", store.LastError);
        Assert.Equal("Newer", store.Snapshot.Find<Host>(host.Id)!.Label);
        Assert.Equal(SaveStatus.Saving, store.SaveStatuses[host.Id]);

        await store.FlushAsync();
        Assert.Equal("Newer", (await repository.GetSnapshotAsync(_personal.Id)).Find<Host>(host.Id)!.Label);
        Assert.Equal(SaveStatus.Saved, store.SaveStatuses[host.Id]);
    });

    private sealed record Gate
    {
        internal TaskCompletionSource Reached { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        internal TaskCompletionSource Release { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        internal Task PassAsync()
        {
            Reached.TrySetResult();
            return Release.Task;
        }
    }

    /// <summary>An in-memory repository that a test can stop in the middle of a call.</summary>
    private sealed class SlowRepository(params Vault[] vaults) : IVaultRepository
    {
        private readonly InMemoryVaultRepository _inner = new(vaults);
        private readonly Dictionary<ObjectId, Gate> _snapshots = [];
        private Gate? _failingSave;

        public event EventHandler<VaultChangedEventArgs>? Changed
        {
            add => _inner.Changed += value;
            remove => _inner.Changed -= value;
        }

        internal Gate HoldSnapshots(ObjectId vaultId) => _snapshots[vaultId] = new Gate();

        internal Gate FailNextSave() => _failingSave = new Gate();

        public Task<IReadOnlyList<Vault>> GetVaultsAsync() => _inner.GetVaultsAsync();

        public async Task<VaultSnapshot> GetSnapshotAsync(ObjectId vaultId)
        {
            if (_snapshots.TryGetValue(vaultId, out var gate))
            {
                await gate.PassAsync();
            }

            return await _inner.GetSnapshotAsync(vaultId);
        }

        public async Task SaveAsync(VaultItem item)
        {
            if (_failingSave is { } gate)
            {
                _failingSave = null;
                await gate.PassAsync();
                throw new IOException("Disk full.");
            }

            await _inner.SaveAsync(item);
        }

        public Task RemoveAsync(IReadOnlyList<ItemId> ids, ObjectId vaultId) => _inner.RemoveAsync(ids, vaultId);

        public Task AddTagAsync(string tag, ObjectId vaultId) => _inner.AddTagAsync(tag, vaultId);

        public Task RenameTagAsync(string tag, string newName, ObjectId vaultId) => _inner.RenameTagAsync(tag, newName, vaultId);

        public Task DeleteTagAsync(string tag, ObjectId vaultId) => _inner.DeleteTagAsync(tag, vaultId);

        public Task<IReadOnlyDictionary<ItemId, ItemId>> TransferAsync(TransferRequest request) => _inner.TransferAsync(request);
    }
}
