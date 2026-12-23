using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>The merge of two edits, and the tables of the cache.</summary>
public class CacheTests
{
    private static readonly JsonObject Base = Document(("address", "a.example.com"), ("label", "Old"));

    private readonly ObjectId _vault = ObjectId.NewId();

    [Fact]
    public void A_merge_keeps_both_sides_and_the_local_value_on_a_tie()
    {
        var local = Base.With("address", JsonValue.From("local.example.com")).With("label", null);
        var remote = Base.With("address", JsonValue.From("remote.example.com")).With("username", JsonValue.From("ops")).With("future", JsonValue.From(["x"]));
        var merged = ItemCodec.Merge(Base, local, remote);
        Assert.Equal("local.example.com", merged["address"]!.AsString());
        Assert.Null(merged["label"]);
        Assert.Equal("ops", merged["username"]!.AsString());
        Assert.Equal(remote["future"], merged["future"]);
    }

    [Fact]
    public void Without_a_common_version_the_local_fields_win()
    {
        var merged = ItemCodec.Merge(null, Document(("port", "1")), Document(("port", "2"), ("comment", "remote")));
        Assert.Equal(("1", "remote"), (merged["port"]!.AsString(), merged["comment"]!.AsString()));
    }

    [Fact]
    public void The_outbox_keeps_one_entry_per_item_with_its_place_and_base()
    {
        using var cache = new SyncCache();
        var (first, second) = (ItemId.NewId(), ItemId.NewId());
        cache.Enqueue(_vault, first, 3, 1, [1]);
        cache.Enqueue(_vault, second, 0, 1, [2]);
        cache.Enqueue(_vault, first, 9, 2, [3]);
        Assert.Equal([first, second], cache.GetOutbox(_vault).Select(entry => entry.ItemId));
        Assert.True(cache.GetOutboxEntry(_vault, first) is { BaseRev: 3, KeyVersion: 2, Edits: 2, Blob: [3] });
        cache.Enqueue(_vault, first, 3, 2, blob: null);
        Assert.True(cache.GetOutboxEntry(_vault, first) is { Blob: null, Edits: 3 });
    }

    [Fact]
    public void The_file_reopens_and_can_be_emptied_and_deleted()
    {
        using var directory = new TempDirectory();
        using (var cache = new SyncCache(directory.Path))
        {
            cache.Enqueue(_vault, ItemId.NewId(), 0, 1, [1]);
        }

        using (var cache = new SyncCache(directory.Path))
        {
            Assert.Equal(1, cache.CountUnsent());
            cache.Wipe();
            Assert.Equal(0, cache.CountUnsent());
        }

        SyncCache.DeleteFiles(directory.Path);
        Assert.Empty(Directory.GetFiles(directory.Path));
    }

    [Fact]
    public void A_failed_transaction_changes_nothing()
    {
        using var cache = new SyncCache();
        Assert.Throws<InvalidOperationException>(() => cache.InTransaction(() =>
        {
            cache.Enqueue(_vault, ItemId.NewId(), 0, 1, [1]);
            throw new InvalidOperationException();
        }));
        Assert.Equal(0, cache.CountUnsent());
    }

    [Fact]
    public void A_damaged_file_is_reported_and_left_alone()
    {
        using var directory = new TempDirectory();
        var path = Path.Combine(directory.Path, SyncCache.SyncFileName);
        File.WriteAllText(path, new string('x', 5000));
        Assert.Equal(SyncError.CacheUnreadable, Assert.Throws<SyncException>(() => new SyncCache(directory.Path)).Error);
        Assert.Equal(5000, new FileInfo(path).Length);
    }

    private static JsonObject Document(params (string Key, string Value)[] members) =>
        JsonObject.Create(members.Select(member => KeyValuePair.Create(member.Key, JsonValue.From(member.Value))));
}
