using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>Two devices of one member (docs/E2E.md §8.4, §9.3).</summary>
public class SyncTests
{
    [Fact]
    public async Task Every_kind_of_item_reaches_the_second_device_and_nothing_readable_leaves_the_first()
    {
        const string Marker = "PLAINTEXT-MARKER-4417";
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var key = new KeyItem { VaultId = vault.Id, Label = Marker, KeyType = "ssh-ed25519", PrivateKey = Marker + "-private" };
        var group = new HostGroup { VaultId = vault.Id, Name = Marker, KeyId = key.Id };
        var host = Harness.NewHost(vault, Marker) with { Password = Marker, ParentId = group.Id, Tags = ["TAG-MARKER"] };
        var known = new KnownHost { VaultId = vault.Id, HostPattern = "app.example.com", KeyType = "ssh-ed25519", PublicKey = Marker };
        foreach (var item in (VaultItem[])[key, group, host, known])
        {
            await first.Repository.SaveAsync(item);
        }

        await first.SyncAsync();
        Assert.Equal(0, first.Repository.GetStatus(vault.Id)!.PendingChanges);
        Assert.True(first.Server.VaultOf(vault.Id).Items.Count >= 5); // The four and the list of tags.
        Assert.All(first.Api.Sent, body => Assert.DoesNotContain("MARKER", body, StringComparison.Ordinal));
        Assert.All(first.Server.VaultOf(vault.Id).Items.Values, item => Assert.False(Contains(Base64Url.Decode(item.Blob!)!, "MARKER")));

        await second.SyncAsync();
        var snapshot = await second.Repository.GetSnapshotAsync(vault.Id);
        Assert.Equal(key.PrivateKey, snapshot.Find<KeyItem>(key.Id)!.PrivateKey);
        Assert.Equal(key.Id, snapshot.Find<HostGroup>(group.Id)!.KeyId);
        Assert.Equal(Marker, snapshot.Find<Host>(host.Id)!.Password);
        Assert.Equal(Marker, snapshot.Find<KnownHost>(known.Id)!.PublicKey);
        Assert.Equal(["TAG-MARKER"], snapshot.Tags);
    }

    [Fact]
    public async Task A_catch_up_reads_every_page()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        second.Api.IsOffline = true;
        for (var index = 0; index < 7; index++)
        {
            await first.Repository.SaveAsync(Harness.NewHost(vault, $"Host {index}"));
        }

        await first.SyncAsync();
        second.Api.IsOffline = false;
        await second.SyncAsync();
        Assert.Equal(7, (await second.Repository.GetSnapshotAsync(vault.Id)).Hosts.Count());
    }

    [Fact]
    public async Task Offline_edits_wait_and_sync_later()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        first.Api.IsOffline = true;
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await first.SyncAsync();
        Assert.Equal((VaultPhase.Offline, 1), StatusOf(first, vault));
        foreach (var port in (int[])[3001, 3002, 3003])
        {
            await first.EditAsync(host, item => item with { Port = port });
        }

        Assert.Equal((VaultPhase.Offline, 1), StatusOf(first, vault));
        first.Api.IsOffline = false;
        await first.SyncAsync();
        Assert.Equal((VaultPhase.Synced, 0), StatusOf(first, vault));
        await second.SyncAsync();
        Assert.Equal(3003, (await second.HostAsync(host))!.Port);
    }

    [Fact]
    public async Task An_item_made_and_deleted_offline_is_never_sent()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        var vault = await device.VaultAsync();
        device.Api.IsOffline = true;
        var host = Harness.NewHost(vault);
        await device.Repository.SaveAsync(host);
        await device.Repository.RemoveAsync([host.Id], vault.Id);
        await Harness.UntilAsync(() => device.Repository.GetStatus(vault.Id)!.PendingChanges == 0);
        device.Api.IsOffline = false;
        await device.SyncAsync();
        Assert.Empty(device.Server.Writes);
    }

    [Fact]
    public async Task A_delete_leaves_a_tombstone()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var host = await SaveOnBothAsync(first, second, vault);
        await second.Repository.RemoveAsync([host.Id], vault.Id);
        await second.SyncAsync();
        Assert.True(first.Server.VaultOf(vault.Id).Items[host.Id.ToString()] is { Deleted: true, Blob: null });
        await first.SyncAsync();
        Assert.Null(await first.HostAsync(host));
    }

    [Fact]
    public async Task What_a_newer_app_wrote_survives_an_edit()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var extras = JsonObject.Create([new("futureField", JsonValue.From(["kept"]))]);
        var host = Harness.NewHost(vault) with { Extras = extras };
        var future = new UnknownItem { VaultId = vault.Id, Extras = JsonObject.Create([new("kind", JsonValue.From("snippet")), new("body", JsonValue.From("echo hi"))]) };
        await first.Repository.SaveAsync(host);
        await first.Repository.SaveAsync(future);
        await first.SyncAsync();
        await second.SyncAsync();
        await second.EditAsync(host, item => item with { Label = "Edited" });
        await second.SyncAsync();
        await first.SyncAsync();
        var snapshot = await first.Repository.GetSnapshotAsync(vault.Id);
        Assert.Equal("Edited", snapshot.Find<Host>(host.Id)!.Label);
        Assert.Equal(extras["futureField"], snapshot.Find<Host>(host.Id)!.Extras["futureField"]);
        Assert.Equal("echo hi", snapshot.Find<UnknownItem>(future.Id)!.Extras["body"]!.AsString());
    }

    [Fact]
    public async Task Edits_of_different_fields_both_survive()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var host = await SaveOnBothAsync(first, second, vault);
        await ConflictAsync(first, second, () => first.EditAsync(host, item => item with { Port = 2222 }),
            () => second.EditAsync(host, item => item with { Username = "deploy" }));
        foreach (var device in (TestDevice[])[first, second])
        {
            Assert.True(await device.HostAsync(host) is { Port: 2222, Username: "deploy", Label: "Original" });
            Assert.Equal((VaultPhase.Synced, 0), StatusOf(device, vault));
        }

        Assert.Equal(3, first.Server.VaultOf(vault.Id).Items[host.Id.ToString()].Rev);
    }

    [Fact]
    public async Task On_the_same_field_the_last_push_wins()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var host = await SaveOnBothAsync(first, second, vault);
        await ConflictAsync(first, second, () => first.EditAsync(host, item => item with { Label = "First" }),
            () => second.EditAsync(host, item => item with { Label = "Second" }));
        Assert.Equal("Second", (await first.HostAsync(host))!.Label);
        Assert.Equal("Second", (await second.HostAsync(host))!.Label);
    }

    [Fact]
    public async Task A_local_delete_beats_a_remote_edit_and_a_local_edit_beats_a_remote_delete()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var deleted = await SaveOnBothAsync(first, second, vault);
        var edited = await SaveOnBothAsync(first, second, vault);
        await ConflictAsync(
            first,
            second,
            async () =>
            {
                await first.EditAsync(deleted, item => item with { Label = "Remote" });
                await first.Repository.RemoveAsync([edited.Id], vault.Id);
            },
            async () =>
            {
                await second.Repository.RemoveAsync([deleted.Id], vault.Id);
                await second.EditAsync(edited, item => item with { Comment = "Still needed" });
            });
        foreach (var device in (TestDevice[])[first, second])
        {
            Assert.Null(await device.HostAsync(deleted));
            Assert.True(await device.HostAsync(edited) is { Comment: "Still needed", Label: "Original" });
        }
    }

    [Fact]
    public async Task A_push_refused_with_a_conflict_pulls_merges_and_tries_again()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var host = await SaveOnBothAsync(first, second, vault);
        second.Api.IsDeaf = true;
        await first.EditAsync(host, item => item with { Port = 2200 });
        await first.SyncAsync();
        await second.EditAsync(host, item => item with { Username = "pushed" });
        await Harness.UntilAsync(() => second.Repository.GetStatus(vault.Id)!.PendingChanges == 0);
        Assert.True(first.Server.VersionConflicts > 0);
        await first.SyncAsync();
        Assert.True(await first.HostAsync(host) is { Port: 2200, Username: "pushed" });
    }

    [Fact]
    public async Task An_edit_made_during_its_own_push_is_pushed_too()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        var vault = await device.VaultAsync();
        var host = Harness.NewHost(vault);
        var deleted = Harness.NewHost(vault);
        device.Server.OnWrite = () =>
        {
            device.Server.OnWrite = null;
            device.Repository.SaveAsync(host with { Label = "Newer" }).Wait();
            device.Repository.RemoveAsync([deleted.Id], vault.Id).Wait();
        };
        device.Api.IsOffline = true;
        await device.Repository.SaveAsync(host);
        device.Api.IsOffline = false;
        await device.SyncAsync();
        await device.SyncAsync();
        Assert.Equal("Newer", (await device.HostAsync(host))!.Label);
        Assert.Equal(2, device.Server.VaultOf(vault.Id).Items[host.Id.ToString()].Rev);

        // Created and deleted again while its creation is on the way: it must not stay on the server.
        device.Server.OnWrite = () =>
        {
            device.Server.OnWrite = null;
            device.Repository.RemoveAsync([deleted.Id], vault.Id).Wait();
        };
        await device.Repository.SaveAsync(deleted);
        await device.SyncAsync();
        await device.SyncAsync();
        Assert.Null(await device.HostAsync(deleted));
        Assert.True(device.Server.VaultOf(vault.Id).Items[deleted.Id.ToString()].Deleted);
    }

    [Theory]
    [InlineData(ApiErrorCode.PayloadTooLarge)]
    [InlineData(ApiErrorCode.LimitExceeded)]
    public async Task A_change_the_server_never_takes_does_not_block_the_next_ones(ApiErrorCode code)
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        var vault = await device.VaultAsync();
        device.Server.WriteFailure = FakeServer.Fail(413, code);
        await device.Repository.SaveAsync(Harness.NewHost(vault, "Refused"));
        await device.SyncAsync();
        device.Server.WriteFailure = null;
        await device.Repository.SaveAsync(Harness.NewHost(vault));
        await device.SyncAsync();
        Assert.Single(device.Server.Writes);
        Assert.Equal((VaultPhase.Synced, 1), StatusOf(device, vault));
        Assert.Equal(2, (await device.Repository.GetSnapshotAsync(vault.Id)).Hosts.Count());
    }

    [Fact]
    public async Task A_busy_server_is_left_alone_for_as_long_as_it_asks()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        var vault = await device.VaultAsync();
        device.Server.WriteFailure = new ApiException(429, ApiErrorCode.RateLimited) { RetryAfter = TimeSpan.FromMinutes(5) };
        await device.Repository.SaveAsync(Harness.NewHost(vault));
        await device.SyncAsync();
        device.Server.WriteFailure = null;
        var before = device.Api.CountOf(nameof(ISyncApi.PutItemAsync));
        await device.Repository.SaveAsync(Harness.NewHost(vault));
        await Task.Delay(100);
        Assert.Equal(before, device.Api.CountOf(nameof(ISyncApi.PutItemAsync)));
        await device.SyncAsync(); // The user asks: now.
        Assert.Equal((VaultPhase.Synced, 0), StatusOf(device, vault));
    }

    [Fact]
    public async Task A_tampered_or_moved_item_is_never_applied()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var host = await SaveOnBothAsync(first, second, vault);
        var other = await SaveOnBothAsync(first, second, vault);
        second.Api.IsDeaf = true;
        lock (first.Server.Gate)
        {
            var stored = first.Server.VaultOf(vault.Id);
            var (one, two) = (stored.Items[host.Id.ToString()], stored.Items[other.Id.ToString()]);
            var bytes = Base64Url.Decode(one.Blob!)!;
            bytes[40] ^= 1;
            stored.Items[one.Id] = one with { Blob = Base64Url.Encode(bytes), Rev = 2, Seq = ++stored.ChangeSeq };
            stored.Items[two.Id] = two with { Blob = one.Blob, Rev = 2, Seq = ++stored.ChangeSeq };
        }

        await second.SyncAsync();
        Assert.Equal("Original", (await second.HostAsync(host))!.Label);
        Assert.Equal("Original", (await second.HostAsync(other))!.Label);
        Assert.Equal(VaultPhase.Synced, StatusOf(second, vault).Phase);
    }

    [Fact]
    public async Task A_move_writes_the_destination_before_it_deletes_the_source()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        var personal = await device.VaultAsync();
        var team = await device.Repository.CreateSharedVaultAsync("Team");
        var host = Harness.NewHost(personal);
        await device.Repository.SaveAsync(host);
        await device.SyncAsync();
        var ids = await device.Repository.TransferAsync(new TransferRequest([host.Id], personal.Id, team.Id, TransferMode.Move));
        await device.SyncAsync();
        Assert.Null(await device.HostAsync(host));
        Assert.Equal("Original", (await device.HostAsync(host with { Id = ids[host.Id], VaultId = team.Id }))!.Label);
        Assert.Equal([(team.Id, false), (personal.Id, true)], device.Server.Writes.TakeLast(2).Select(write => (write.VaultId, write.IsDelete)));
    }

    [Fact]
    public async Task Tags_without_a_host_sync_too()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        await first.Repository.AddTagAsync("staging", vault.Id);
        await first.Repository.RenameTagAsync("staging", "stage", vault.Id);
        await first.SyncAsync();
        await second.SyncAsync();
        Assert.Equal(["stage"], (await second.Repository.GetSnapshotAsync(vault.Id)).Tags);
        await second.Repository.DeleteTagAsync("stage", vault.Id);
        await second.SyncAsync();
        await first.SyncAsync();
        Assert.Empty((await first.Repository.GetSnapshotAsync(vault.Id)).Tags);
    }

    [Fact]
    public async Task A_change_on_one_device_arrives_on_the_other_by_itself()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        List<ObjectId?> changes = [];
        second.Repository.Changed += (_, change) => changes.Add(change.VaultId);
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await Harness.UntilAsync(() => second.HostAsync(host).Result is not null);
        await Harness.UntilAsync(() => changes.Contains(vault.Id));
    }

    [Fact]
    public async Task Edits_from_many_threads_are_all_kept()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        await Task.WhenAll(Enumerable.Range(0, 24).Select(index =>
            (index % 2 == 0 ? first : second).Repository.SaveAsync(Harness.NewHost(vault, $"Host {index}"))));
        await first.SyncAsync();
        await second.SyncAsync();
        await first.SyncAsync();
        foreach (var device in (TestDevice[])[first, second])
        {
            Assert.Equal(24, (await device.Repository.GetSnapshotAsync(vault.Id)).Hosts.Count());
            Assert.Equal((VaultPhase.Synced, 0), StatusOf(device, vault));
        }
    }

    internal static bool Contains(byte[] bytes, string marker) => bytes.AsSpan().IndexOf(System.Text.Encoding.UTF8.GetBytes(marker)) >= 0;

    private static (VaultPhase Phase, int Pending) StatusOf(TestDevice device, Vault vault) =>
        device.Repository.GetStatus(vault.Id) is { } status ? (status.Phase, status.PendingChanges) : default;

    private static async Task<Host> SaveOnBothAsync(TestDevice first, TestDevice second, Vault vault)
    {
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await first.SyncAsync();
        await second.SyncAsync();
        Assert.NotNull(await second.HostAsync(host));
        return host;
    }

    /// <summary>The second device edits offline, the first one pushes meanwhile; then both sync.</summary>
    private static async Task ConflictAsync(TestDevice first, TestDevice second, Func<Task> onFirst, Func<Task> onSecond)
    {
        second.Api.IsOffline = true;
        await onSecond();
        await onFirst();
        await first.SyncAsync();
        second.Api.IsOffline = false;
        await second.SyncAsync();
        await first.SyncAsync();
    }
}
