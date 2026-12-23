using CoperaSSH.Crypto;

namespace CoperaSSH.Core.Tests;

public class VaultStoreTests
{
    private readonly Vault _personal = VaultBuilder.NewVault();
    private readonly Vault _shared = VaultBuilder.NewVault("Vault Shared", VaultKind.Shared);
    private readonly InMemoryVaultRepository _repository;

    public VaultStoreTests() => _repository = new InMemoryVaultRepository(_shared, _personal);

    [Fact]
    public void Starts_on_the_personal_vault_or_the_given_one() => UiThread.Run(async () =>
    {
        using var store = await Start();
        Assert.Equal(_personal.Id, store.CurrentVaultId);
        await store.StartAsync(_shared.Id);
        Assert.Equal(_shared.Id, store.CurrentVaultId);
    });

    [Fact]
    public void Typing_shows_at_once_and_saves_only_the_last_value() => UiThread.Run(async () =>
    {
        using var store = await Start(30);
        var host = NewHost();
        foreach (var label in new[] { "W", "We", "Web" })
        {
            store.Update(host with { Label = label, Tags = ["prod"] });
        }

        Assert.Equal("Web", store.Snapshot.Find<Host>(host.Id)!.Label);
        Assert.Equal(["prod"], store.Snapshot.Tags);
        Assert.Equal(SaveStatus.Saving, store.SaveStatuses[host.Id]);
        Assert.Empty((await Stored()).Items);
        await UiThread.Until(() => store.SaveStatuses[host.Id] == SaveStatus.Saved);
        Assert.Equal("Web", (await Stored()).Find<Host>(host.Id)!.Label);
    });

    [Fact]
    public void An_edit_of_another_vault_or_a_group_cycle_is_ignored() => UiThread.Run(async () =>
    {
        using var store = await Start();
        store.Update(NewHost() with { VaultId = _shared.Id });
        Assert.Empty(store.Snapshot.Items);
        var parent = new HostGroup { VaultId = _personal.Id, Name = "Parent" };
        var child = new HostGroup { VaultId = _personal.Id, Name = "Child", ParentId = parent.Id };
        await store.SaveAsync(parent);
        await store.SaveAsync(child);
        store.Update(parent with { ParentId = child.Id });
        Assert.Equal("A group cannot be inside itself.", store.LastError);
        Assert.Null(store.Snapshot.Find<HostGroup>(parent.Id)!.ParentId);
    });

    [Fact]
    public void A_refused_save_is_reported_and_reverted() => UiThread.Run(async () =>
    {
        using var store = await Start();
        var host = NewHost() with { ParentId = ItemId.NewId() };
        await store.SaveAsync(host);
        Assert.Equal("A referenced group or key is not in this vault.", store.LastError);
        Assert.Equal(SaveStatus.Idle, store.SaveStatuses[host.Id]);
        Assert.Empty(store.Snapshot.Items);
    });

    [Fact]
    public void Switching_vaults_saves_what_is_pending() => UiThread.Run(async () =>
    {
        using var store = await Start(60_000);
        var host = NewHost();
        store.Update(host);
        await store.SwitchVaultAsync(_shared.Id);
        Assert.Empty(store.Snapshot.Items);
        Assert.NotNull((await Stored()).Find<Host>(host.Id));
        await store.SwitchVaultAsync(ObjectId.NewId());
        Assert.Equal("That vault is not available.", store.LastError);
        Assert.Equal(_shared.Id, store.CurrentVaultId);
    });

    [Fact]
    public void A_change_from_elsewhere_reloads_without_undoing_typing() => UiThread.Run(async () =>
    {
        using var store = await Start(60_000);
        var host = NewHost();
        await store.SaveAsync(host);
        store.Update(host with { Label = "Typing" });
        var remote = NewHost();
        await Task.Run(() => _repository.SaveAsync(remote));
        await UiThread.Until(() => store.Snapshot.Find<Host>(remote.Id) is not null);
        Assert.Equal("Typing", store.Snapshot.Find<Host>(host.Id)!.Label);
        Assert.Equal(SaveStatus.Saving, store.SaveStatuses[host.Id]);
    });

    [Fact]
    public void Duplicate_remove_and_transfer() => UiThread.Run(async () =>
    {
        using var store = await Start(60_000);
        var key = VaultBuilder.NewKey(_personal.Id);
        var host = NewHost() with { KeyId = key.Id };
        await store.SaveAsync(key);
        store.Update(host with { Label = "Edited" });
        var copy = await store.DuplicateAsync(host.Id);
        Assert.Equal("Edited", store.Snapshot.Find<Host>(copy)!.Label);
        Assert.Null(await store.DuplicateAsync(ItemId.NewId()));
        await store.RemoveAsync([copy!.Value]);
        Assert.Single(store.Snapshot.Hosts);

        await store.TransferAsync([host.Id], _shared.Id, TransferMode.Move, KeyReferencePolicy.CopyKeys);
        Assert.Null(store.LastError);
        Assert.Empty(store.Snapshot.Hosts);
        var target = await _repository.GetSnapshotAsync(_shared.Id);
        Assert.True(target.HasKey(Assert.Single(target.Hosts).KeyId));
    });

    [Fact]
    public void Tags_through_the_store() => UiThread.Run(async () =>
    {
        using var store = await Start();
        var host = NewHost() with { Tags = ["prod"] };
        await store.SaveAsync(host);
        await store.AddTagAsync("web");
        await store.RenameTagAsync("prod", "production");
        Assert.Equal(["production"], store.Snapshot.Find<Host>(host.Id)!.Tags);
        await store.DeleteTagAsync("production");
        Assert.Equal(["web"], store.Snapshot.Tags);
    });

    [Fact]
    public void Key_references_follow_what_a_transfer_would_copy() => UiThread.Run(async () =>
    {
        using var store = await Start();
        var key = VaultBuilder.NewKey(_personal.Id);
        var keyed = new HostGroup { VaultId = _personal.Id, Name = "Keyed", KeyId = key.Id };
        var child = new HostGroup { VaultId = _personal.Id, Name = "Child", ParentId = keyed.Id };
        var plain = new HostGroup { VaultId = _personal.Id, Name = "Plain" };
        var withKeyedHost = new HostGroup { VaultId = _personal.Id, Name = "Plain Two" };
        var inherited = NewHost() with { ParentId = child.Id };
        var none = NewHost() with { ParentId = plain.Id };
        var own = NewHost() with { ParentId = withKeyedHost.Id, KeyId = key.Id };
        foreach (var item in new VaultItem[] { key, keyed, child, plain, withKeyedHost, inherited, none, own })
        {
            await store.SaveAsync(item);
        }

        Assert.All([own.Id, inherited.Id, keyed.Id, child.Id, withKeyedHost.Id], id => Assert.True(store.ReferencesKeys([id])));
        Assert.All([none.Id, plain.Id, key.Id, ItemId.NewId()], id => Assert.False(store.ReferencesKeys([id])));
        Assert.True(store.ReferencesKeys([none.Id, own.Id]));
        await store.RemoveAsync([key.Id]);
        Assert.False(store.ReferencesKeys([own.Id, keyed.Id]));
    });

    private Host NewHost() => new() { VaultId = _personal.Id, Address = "web.example.com" };

    private Task<VaultSnapshot> Stored() => _repository.GetSnapshotAsync(_personal.Id);

    private async Task<VaultStore> Start(int delayMilliseconds = 5)
    {
        var store = new VaultStore(_repository, VaultBuilder.NewVault("Placeholder")) { SaveDelay = TimeSpan.FromMilliseconds(delayMilliseconds) };
        await store.StartAsync();
        return store;
    }
}
