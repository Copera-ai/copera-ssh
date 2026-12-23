using CoperaSSH.Crypto;

namespace CoperaSSH.Core.Tests;

/// <summary>
/// Source vault: a key; group Prod (with the key) › group Database; host API in Prod (inherits the key), host DB in Database
/// and host Bastion at the root (both name the key).
/// </summary>
public class TransferTests
{
    private readonly VaultBuilder _source = new();
    private readonly VaultBuilder _target = new();
    private readonly KeyItem _key;
    private readonly HostGroup _prod;
    private readonly HostGroup _database;
    private readonly Host _api;
    private readonly Host _db;
    private readonly Host _bastion;

    public TransferTests()
    {
        _key = _source.Key("Deploy Key");
        _prod = _source.Add(_source.Group("Prod") with { KeyId = _key.Id });
        _database = _source.Group("Database", _prod.Id);
        _api = _source.Host("API", parent: _prod.Id, tags: "prod");
        _db = _source.Add(_source.Host("DB", parent: _database.Id, tags: "db") with { KeyId = _key.Id });
        _bastion = _source.Add(_source.Host("Bastion") with
        {
            KeyId = _key.Id,
            Extras = JsonObject.Empty.With("jumpHostIds", JsonValue.From([_api.Id.ToString()])).With("agentForwarding", JsonValue.From(true)),
        });
    }

    [Fact]
    public void Copying_a_group_carries_its_subtree_under_new_ids()
    {
        var (target, source, map) = Transfer([_prod.Id]);
        Assert.Null(source);
        ItemId[] old = [_prod.Id, _database.Id, _api.Id, _db.Id, _key.Id];
        Assert.Equal(old.Order(), map.Keys.Order());
        Assert.Empty(map.Values.Intersect(old));
        Assert.Equal(map.Values.Order(), target.Items.Keys.Order());
        Assert.All(target.Items.Values, item => Assert.Equal(_target.VaultId, item.VaultId));

        Assert.Null(target.Find<HostGroup>(map[_prod.Id])!.ParentId);
        Assert.Equal(map[_prod.Id], target.Find<HostGroup>(map[_database.Id])!.ParentId);
        Assert.Equal(map[_prod.Id], target.Find<Host>(map[_api.Id])!.ParentId);
        Assert.Equal(map[_database.Id], target.Find<Host>(map[_db.Id])!.ParentId);
        Assert.Equal("fixture-private", target.Find<KeyItem>(map[_key.Id])!.PrivateKey);
        Assert.Equal(map[_key.Id], ConfigResolver.Resolve(target.Find<Host>(map[_api.Id])!, target).KeyId);
        Assert.Equal(["db", "prod"], target.Tags);
    }

    [Fact]
    public void A_shared_key_is_copied_once()
    {
        var (target, _, map) = Transfer([_bastion.Id, _db.Id, _prod.Id, _db.Id]);
        Assert.Equal(map[_key.Id], Assert.Single(target.Keys).Id);
        Assert.Equal(3, target.Hosts.Count());
    }

    [Fact]
    public void Dropping_keys_removes_the_references_except_to_a_transferred_key()
    {
        var dropped = Transfer([_prod.Id, _bastion.Id], keys: KeyReferencePolicy.DropKeys);
        Assert.Empty(dropped.Target.Keys);
        Assert.All(dropped.Target.Items.Values.OfType<ConnectionItem>(), item => Assert.Null(item.KeyId));
        var withKey = Transfer([_bastion.Id, _key.Id], keys: KeyReferencePolicy.DropKeys);
        Assert.Equal(withKey.IdMap[_key.Id], withKey.Target.Find<Host>(withKey.IdMap[_bastion.Id])!.KeyId);
        Assert.Single(withKey.Target.Keys);
    }

    [Fact]
    public void A_key_inherited_from_a_group_left_behind_becomes_explicit()
    {
        // The host's own key is dangling, so it is skipped as the resolver does.
        var stale = _source.Add(_source.Host("Stale", parent: _prod.Id) with { KeyId = ItemId.NewId() });
        foreach (var id in new[] { _api.Id, _database.Id, stale.Id })
        {
            var (target, _, map) = Transfer([id]);
            var top = target.Find<ConnectionItem>(map[id])!;
            Assert.Null(top.ParentId);
            Assert.Equal(map[_key.Id], top.KeyId);
            Assert.Null(Transfer([id], keys: KeyReferencePolicy.DropKeys).Target.Items.Values.OfType<ConnectionItem>().First().KeyId);
        }
    }

    [Fact]
    public void Jump_hosts_are_dropped_across_vaults_and_kept_inside_one()
    {
        var (target, _, map) = Transfer([_bastion.Id]);
        Assert.Equal(["agentForwarding"], target.Find<Host>(map[_bastion.Id])!.Extras.Members.Select(member => member.Key));

        var request = new TransferRequest([_bastion.Id], _source.VaultId, _source.VaultId) { Keys = KeyReferencePolicy.DropKeys };
        var same = VaultTransfer.Plan(request, _source.Snapshot, _source.Snapshot)!;
        var copy = same.Target.Find<Host>(same.IdMap[_bastion.Id])!;
        Assert.Equal((_key.Id, _bastion.Extras), (copy.KeyId, copy.Extras));
        Assert.Null(VaultTransfer.Plan(request with { Mode = TransferMode.Move }, _source.Snapshot, _source.Snapshot));
    }

    [Fact]
    public void Moving_deletes_exactly_what_was_moved()
    {
        var group = Transfer([_prod.Id], TransferMode.Move);
        Assert.Equal(new[] { _bastion.Id, _key.Id }.Order(), group.Source!.Items.Keys.Order());
        var host = Transfer([_db.Id], TransferMode.Move);
        Assert.Equal(_source.Snapshot.Items.Keys.Where(id => id != _db.Id).Order(), host.Source!.Items.Keys.Order());
    }

    [Fact]
    public void Top_items_land_under_the_destination_group()
    {
        var parent = _target.Group("Imported");
        var (target, _, map) = Transfer([_prod.Id, _bastion.Id], parent: parent.Id);
        Assert.Equal(parent.Id, target.Find<HostGroup>(map[_prod.Id])!.ParentId);
        Assert.Equal(map[_prod.Id], target.Find<HostGroup>(map[_database.Id])!.ParentId);
        Assert.Equal(parent.Id, target.Find<Host>(map[_bastion.Id])!.ParentId);
    }

    [Fact]
    public void A_missing_item_or_destination_group_stops_the_transfer()
    {
        var missing = ItemId.NewId();
        var item = Assert.Throws<VaultRepositoryException>(() => Transfer([_bastion.Id, missing]));
        Assert.Equal((VaultRepositoryError.ItemNotFound, missing), (item.Error, item.ItemId));
        var parent = Assert.Throws<VaultRepositoryException>(() => Transfer([_bastion.Id], parent: _prod.Id));
        Assert.Equal((VaultRepositoryError.InvalidReference, _prod.Id), (parent.Error, parent.ItemId));
    }

    [Fact]
    public async Task The_repository_commits_both_vaults_destination_first()
    {
        var repository = new InMemoryVaultRepository(_source.Snapshot.Vault, _target.Snapshot.Vault);
        await repository.SaveAsync(_key);
        List<ObjectId?> changes = [];
        repository.Changed += (_, change) => changes.Add(change.VaultId);
        var map = await repository.TransferAsync(new TransferRequest([_key.Id], _source.VaultId, _target.VaultId, TransferMode.Move));
        Assert.Equal([_target.VaultId, _source.VaultId], changes);
        Assert.Empty((await repository.GetSnapshotAsync(_source.VaultId)).Items);
        Assert.True((await repository.GetSnapshotAsync(_target.VaultId)).HasKey(map[_key.Id]));
    }

    private TransferResult Transfer(
        ItemId[] ids, TransferMode mode = TransferMode.Copy, ItemId? parent = null, KeyReferencePolicy keys = KeyReferencePolicy.CopyKeys) =>
        VaultTransfer.Plan(
            new TransferRequest(ids, _source.VaultId, _target.VaultId, mode) { DestinationParent = parent, Keys = keys },
            _source.Snapshot, _target.Snapshot)!;
}
