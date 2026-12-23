using CoperaSSH.Crypto;

namespace CoperaSSH.Core.Tests;

public class RepositoryTests
{
    private readonly Vault _vault = VaultBuilder.NewVault();
    private readonly Vault _other = VaultBuilder.NewVault("Vault Beta", VaultKind.Shared);
    private readonly InMemoryVaultRepository _repository;

    public RepositoryTests() => _repository = new InMemoryVaultRepository(_vault, _other);

    [Fact]
    public async Task Vaults_keep_their_order_and_are_added_once()
    {
        List<ObjectId?> changes = [];
        _repository.Changed += (_, change) => changes.Add(change.VaultId);
        _repository.AddVault(_vault);
        var third = VaultBuilder.NewVault("Vault Gamma");
        _repository.AddVault(third);
        Assert.Equal([_vault, _other, third], await _repository.GetVaultsAsync());
        Assert.Equal([null], changes);
    }

    [Fact]
    public async Task A_missing_vault_is_refused_by_every_call()
    {
        var missing = ObjectId.NewId();
        await Refuses(VaultRepositoryError.VaultNotFound, null, () => _repository.GetSnapshotAsync(missing));
        await Refuses(VaultRepositoryError.VaultNotFound, null, () => _repository.SaveAsync(NewHost() with { VaultId = missing }));
        await Refuses(VaultRepositoryError.VaultNotFound, null, () => _repository.AddTagAsync("x", missing));
        await Refuses(VaultRepositoryError.VaultNotFound, null, () => _repository.TransferAsync(new TransferRequest([], _vault.Id, missing)));
    }

    [Fact]
    public async Task Every_kind_is_stored_in_its_own_vault()
    {
        var key = await Save(VaultBuilder.NewKey(_vault.Id));
        var group = await Save(new HostGroup { VaultId = _vault.Id, Name = "Prod", KeyId = key.Id });
        var host = await Save(NewHost() with { KeyId = key.Id, ParentId = group.Id });
        var unknown = await Save(new UnknownItem { VaultId = _vault.Id, Extras = JsonObject.Empty.With("kind", JsonValue.From("snippet")) });
        var snapshot = await Snapshot();
        Assert.Equal(new[] { key.Id, group.Id, host.Id, unknown.Id }.Order(), snapshot.Items.Keys.Order());
        Assert.Equal(unknown.Extras, snapshot.Find<UnknownItem>(unknown.Id)!.Extras);
        Assert.Null(snapshot.Find<Host>(key.Id));
        Assert.Empty((await _repository.GetSnapshotAsync(_other.Id)).Items);
    }

    [Fact]
    public async Task References_must_exist_in_the_vault_and_be_of_the_right_kind()
    {
        var key = await Save(VaultBuilder.NewKey(_vault.Id));
        var group = await Save(new HostGroup { VaultId = _vault.Id, Name = "Prod" });
        var foreignKey = await Save(VaultBuilder.NewKey(_other.Id));
        var missing = ItemId.NewId();
        foreach (var parent in new[] { missing, key.Id })
        {
            await Refuses(VaultRepositoryError.InvalidReference, parent, () => _repository.SaveAsync(NewHost() with { ParentId = parent }));
        }

        foreach (var keyId in new[] { missing, group.Id, foreignKey.Id })
        {
            await Refuses(VaultRepositoryError.InvalidReference, keyId, () => _repository.SaveAsync(NewHost() with { KeyId = keyId }));
            await Refuses(
                VaultRepositoryError.InvalidReference, keyId, () => _repository.SaveAsync(group with { Id = ItemId.NewId(), KeyId = keyId }));
        }

        Assert.Empty((await Snapshot()).Hosts);
    }

    [Fact]
    public async Task A_group_cannot_be_inside_itself()
    {
        var a = await Save(new HostGroup { VaultId = _vault.Id, Name = "A" });
        var b = await Save(new HostGroup { VaultId = _vault.Id, Name = "B", ParentId = a.Id });
        var c = await Save(new HostGroup { VaultId = _vault.Id, Name = "C", ParentId = b.Id });
        await Refuses(VaultRepositoryError.Cycle, a.Id, () => _repository.SaveAsync(a with { ParentId = c.Id }));
        await Refuses(VaultRepositoryError.Cycle, a.Id, () => _repository.SaveAsync(a with { ParentId = a.Id }));
        Assert.Null((await Snapshot()).Find<HostGroup>(a.Id)!.ParentId);
    }

    [Fact]
    public async Task Removing_a_group_removes_its_subtree_and_moves_its_hosts_up()
    {
        var top = await Save(new HostGroup { VaultId = _vault.Id, Name = "Top" });
        var removed = await Save(new HostGroup { VaultId = _vault.Id, Name = "Removed", ParentId = top.Id });
        var child = await Save(new HostGroup { VaultId = _vault.Id, Name = "Child", ParentId = removed.Id });
        var inRemoved = await Save(NewHost() with { ParentId = removed.Id });
        var inChild = await Save(NewHost() with { ParentId = child.Id });
        await _repository.RemoveAsync([removed.Id, ItemId.NewId()], _vault.Id);
        var snapshot = await Snapshot();
        Assert.Equal([top.Id], snapshot.Groups.Select(group => group.Id));
        Assert.All([inRemoved.Id, inChild.Id], id => Assert.Equal(top.Id, snapshot.Find<Host>(id)!.ParentId));
        await _repository.RemoveAsync([top.Id], _vault.Id);
        Assert.All((await Snapshot()).Hosts, host => Assert.Null(host.ParentId));
    }

    [Fact]
    public async Task Removing_a_key_leaves_references_that_read_as_unset()
    {
        var key = await Save(VaultBuilder.NewKey(_vault.Id));
        var host = await Save(NewHost() with { KeyId = key.Id });
        await _repository.RemoveAsync([key.Id], _vault.Id);
        var snapshot = await Snapshot();
        var stored = snapshot.Find<Host>(host.Id)!;
        Assert.Equal(key.Id, stored.KeyId);
        Assert.Null(ConfigResolver.Resolve(stored, snapshot).KeyId);
    }

    [Fact]
    public async Task Saving_cleans_tags_and_stamps_the_update()
    {
        var host = await Save(NewHost() with { Tags = [" prod ", "", "   ", "prod", "web "], Metadata = VaultBuilder.Created(0) });
        var stored = (await Snapshot()).Find<Host>(host.Id)!;
        Assert.Equal(["prod", "web"], stored.Tags);
        Assert.Equal(host.Metadata.CreatedAt, stored.Metadata.CreatedAt);
        Assert.True(stored.Metadata.UpdatedAt > host.Metadata.UpdatedAt);
    }

    [Fact]
    public async Task Tags_are_sorted_and_outlive_their_hosts()
    {
        var host = await Save(NewHost() with { Tags = ["web", "Prod"] });
        await _repository.AddTagAsync("  db ", _vault.Id);
        await _repository.AddTagAsync("   ", _vault.Id);
        await _repository.RemoveAsync([host.Id], _vault.Id);
        Assert.Equal(["db", "Prod", "web"], (await Snapshot()).Tags);
    }

    [Fact]
    public async Task Renaming_a_tag_merges_and_deleting_removes_it_everywhere()
    {
        var host = await Save(NewHost() with { Tags = ["prod", "web", "live"] });
        await _repository.RenameTagAsync("prod", "   ", _vault.Id);
        await _repository.RenameTagAsync("prod", " live ", _vault.Id);
        var renamed = await Snapshot();
        Assert.Equal(["live", "web"], renamed.Find<Host>(host.Id)!.Tags);
        Assert.Equal(["live", "web"], renamed.Tags);
        await _repository.DeleteTagAsync("live", _vault.Id);
        var deleted = await Snapshot();
        Assert.Equal(["web"], deleted.Find<Host>(host.Id)!.Tags);
        Assert.Equal(["web"], deleted.Tags);
    }

    private Host NewHost() => new() { VaultId = _vault.Id, Address = "web.example.com" };

    private Task<VaultSnapshot> Snapshot() => _repository.GetSnapshotAsync(_vault.Id);

    private async Task<T> Save<T>(T item)
        where T : VaultItem
    {
        await _repository.SaveAsync(item);
        return item;
    }

    private static async Task Refuses(VaultRepositoryError error, ItemId? item, Func<Task> action)
    {
        var exception = await Assert.ThrowsAsync<VaultRepositoryException>(action);
        Assert.Equal((error, item), (exception.Error, exception.ItemId));
        Assert.EndsWith(".", exception.Message, StringComparison.Ordinal);
    }
}
