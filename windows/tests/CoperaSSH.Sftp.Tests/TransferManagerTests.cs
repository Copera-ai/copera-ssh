namespace CoperaSSH.Sftp.Tests;

public sealed class TransferManagerTests : IDisposable
{
    private readonly TempFolder _folder = new();
    private readonly LocalFileSystem _local;
    private readonly MemoryServer _server = new MemoryServer().Folder("/data");
    private readonly List<TransferConflict> _conflicts = [];

    public TransferManagerTests() => _local = new LocalFileSystem(_folder.Path, windowsNames: true);

    public void Dispose() => _folder.Dispose();

    [Fact]
    public async Task Files_copy_in_every_direction()
    {
        _server.File("/data/a.txt", "from server");
        _folder.Write("b.txt", "from here");
        var other = new MemoryServer().Folder("/in");
        await using var transfers = new TransferManager();

        var down = await CopyAsync(transfers, new(_server, "/data/a.txt", _local, _folder.Path));
        var up = await CopyAsync(transfers, new(_local, _folder["b.txt"], _server, "/data"));
        var across = await CopyAsync(transfers, new(_server, "/data/b.txt", other, "/in"));

        Assert.Equal(("from server", "from here", "from here"), (_folder.Read("a.txt"), _server.Text("/data/b.txt"), other.Text("/in/b.txt")));
        Assert.Equal(
            [TransferDirection.Download, TransferDirection.Upload, TransferDirection.RemoteCopy],
            new[] { down, up, across }.Select(progress => progress.Request.Direction));
        Assert.Equal((11L, 11L, 1, 1, 1.0), (down.BytesDone, down.BytesTotal, down.FilesDone, down.FilesTotal, down.Fraction));
        Assert.True(down.Notes.IsEmpty);
    }

    [Fact]
    public async Task A_folder_arrives_whole_with_names_that_Windows_accepts()
    {
        _server.Folder("/data/tree").Folder("/data/tree/sub").File("/data/tree/sub/x.txt", "x").File("/data/tree/File.txt", "1")
            .File("/data/tree/file.txt", "2").File("/data/tree/a:b", "3").File("/data/tree/a_b", "4").File("/data/tree/aux.c", "5")
            .Folder("/data/tree/empty").Link("/data/tree/loop", "/data/tree");
        await using var transfers = new TransferManager();

        var result = await CopyAsync(transfers, new(_server, "/data/tree", _local, _folder.Path));

        Assert.Equal(TransferState.Completed, result.State);
        Assert.Equal(
            ["tree", "tree/File.txt", "tree/a_b", "tree/a_b 2", "tree/aux_.c", "tree/empty", "tree/file 2.txt", "tree/sub", "tree/sub/x.txt"],
            _folder.Everything());
        Assert.Equal(("4", "3", "1", "2"), (
            _folder.Read("tree/a_b"), _folder.Read("tree/a_b 2"), _folder.Read("tree/File.txt"), _folder.Read("tree/file 2.txt")));
        Assert.Equal(["loop"], result.Notes.SkippedLinks);
        Assert.Equal(["a:b", "aux.c", "file.txt"], result.Notes.Renamed.Select(item => item.Original).Order(StringComparer.Ordinal));
    }

    [Fact]
    public async Task A_hostile_server_cannot_write_outside_the_folder()
    {
        Directory.CreateDirectory(_folder["chosen"]);
        _server.Folder("/data/tree").File("/data/tree/../../evil", "x").File("/data/tree/..\\..\\evil", "x")
            .File("/data/tree/C:\\evil", "x").Folder("/data/tree/..").File("/data/tree/../evil2", "x");
        await using var transfers = new TransferManager();

        var result = await CopyAsync(transfers, new(_server, "/data/tree", _local, _folder["chosen"]));

        Assert.Equal(TransferState.Completed, result.State);
        Assert.All(_folder.Everything(), path => Assert.StartsWith("chosen", path, StringComparison.Ordinal));
        Assert.Equal(4, result.Notes.Renamed.Count);
    }

    [Fact]
    public async Task Merging_does_not_follow_links_out_of_the_folder()
    {
        _folder.Write("outside/file.txt", "keep");
        Directory.CreateDirectory(_folder["in/tree"]);
        File.CreateSymbolicLink(_folder["in/tree/file.txt"], _folder["outside/file.txt"]);
        _server.Folder("/data/tree").File("/data/tree/file.txt", "new").Folder("/data/tree/sub").File("/data/tree/sub/x", "x");
        await using var transfers = Manager(ConflictResolution.Overwrite);

        Assert.Equal(TransferState.Completed, (await CopyAsync(transfers, new(_server, "/data/tree", _local, _folder["in"]))).State);
        Assert.Equal(("keep", "new"), (_folder.Read("outside/file.txt"), _folder.Read("in/tree/file.txt")));

        Directory.Delete(_folder["in/tree/sub"], recursive: true);
        Directory.CreateSymbolicLink(_folder["in/tree/sub"], _folder["outside"]);
        Assert.Equal(TransferState.Failed, (await CopyAsync(transfers, new(_server, "/data/tree", _local, _folder["in"]))).State);
        Assert.Equal(["outside/file.txt"], _folder.Everything().Where(path => path.StartsWith("outside/", StringComparison.Ordinal)));
    }

    [Fact]
    public async Task Cancelling_keeps_the_old_file_and_leaves_no_part()
    {
        _folder.Write("a.txt", "old");
        _server.File("/data/a.txt", new string('n', 1000)).Hold = new TaskCompletionSource();
        await using var transfers = Manager(ConflictResolution.Overwrite);

        var id = transfers.Enqueue(new(_server, "/data/a.txt", _local, _folder.Path));
        await UiThread.Until(() => transfers.Transfers[0].BytesDone == 500);
        transfers.Cancel(id);

        Assert.Equal(TransferState.Cancelled, (await transfers.WaitAsync(id))!.State);
        Assert.Equal(["a.txt"], _folder.Everything());
        Assert.Equal("old", _folder.Read("a.txt"));
    }

    [Fact]
    public async Task A_folder_stays_when_the_file_that_replaces_it_fails()
    {
        _folder.Write("work/a/b.txt", "old");
        _server.File("/data/work", "new").Broken.Add("/data/work");
        await using var transfers = Manager(ConflictResolution.Overwrite);

        var result = await CopyAsync(transfers, new(_server, "/data/work", _local, _folder.Path));

        Assert.Equal(TransferState.Failed, result.State);
        Assert.Equal(["work", "work/a", "work/a/b.txt"], _folder.Everything());
        Assert.False(Assert.Single(_conflicts).StoppingLosesExisting);
    }

    [Fact]
    public async Task A_folder_stays_when_the_copy_that_replaces_it_is_cancelled()
    {
        _server.Folder("/data/work").File("/data/work/old", "old");
        _folder.Write("work", new string('n', 10));
        var other = new MemoryServer().Folder("/data").File("/data/work", "new contents");
        other.Hold = new TaskCompletionSource();
        await using var transfers = Manager(ConflictResolution.Overwrite);

        var id = transfers.Enqueue(new(other, "/data/work", _server, "/data"));
        await UiThread.Until(() => transfers.Transfers[0].BytesDone > 0);
        transfers.Cancel(id);

        Assert.Equal(TransferState.Cancelled, (await transfers.WaitAsync(id))!.State);
        Assert.Equal(["/data", "/data/work", "/data/work/old"], _server.Everything());
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_file_and_a_folder_replace_each_other_completely(bool up)
    {
        _folder.Write("work/a/b.txt", "in a folder");
        _server.File("/data/work", "a file");
        await using var transfers = Manager(ConflictResolution.Overwrite);

        var result = await CopyAsync(transfers, up
            ? new(_local, _folder["work"], _server, "/data")
            : new(_server, "/data/work", _local, _folder.Path));

        Assert.Equal(TransferState.Completed, result.State);
        if (up)
        {
            Assert.Equal(["/data", "/data/work", "/data/work/a", "/data/work/a/b.txt"], _server.Everything());
            Assert.Equal("in a folder", _server.Text("/data/work/a/b.txt"));
        }
        else
        {
            Assert.Equal(["work"], _folder.Everything());
            Assert.Equal("a file", _folder.Read("work"));
        }
    }

    [Fact]
    public async Task An_answer_for_all_about_a_file_does_not_count_for_a_folder()
    {
        _folder.Write("a", "old");
        _folder.Write("b", "old");
        _folder.Write("work/kept", "old");
        _server.File("/data/a", "new").File("/data/b", "new").File("/data/work", "new");
        await using var transfers = new TransferManager((conflict, _) =>
        {
            _conflicts.Add(conflict);
            return Task.FromResult(new ConflictDecision(
                conflict.Existing.Kind == FileKind.File ? ConflictResolution.Overwrite : ConflictResolution.Skip, ApplyToAll: true));
        });

        foreach (var name in new[] { "a", "work", "b" })
        {
            await CopyAsync(transfers, new(_server, $"/data/{name}", _local, _folder.Path));
        }

        Assert.Equal(["a", "work"], _conflicts.Select(conflict => conflict.Existing.Name));
        Assert.Equal(("new", "new", "old"), (_folder.Read("a"), _folder.Read("b"), _folder.Read("work/kept")));
    }

    [Fact]
    public async Task An_answer_for_all_does_not_count_for_a_risk_it_was_not_told()
    {
        _server.Folder("/to");
        foreach (var name in new[] { "a", "b", "c" })
        {
            _folder.Write($"{name}/x", "new");
            _server.Folder($"/to/{name}");
        }

        await using var transfers = new TransferManager((conflict, _) =>
        {
            _conflicts.Add(conflict);
            return Task.FromResult(new ConflictDecision(ConflictResolution.Overwrite, ApplyToAll: true));
        });

        await CopyAsync(transfers, new(_local, _folder["a"], _server, "/to"));
        _server.MayHideLinks = true;
        await CopyAsync(transfers, new(_local, _folder["b"], _server, "/to"));
        await CopyAsync(transfers, new(_local, _folder["c"], _server, "/to"));

        Assert.Equal([("a", false), ("b", true)], _conflicts.Select(conflict => (conflict.Existing.Name, conflict.MayLeadElsewhere)));
        Assert.Equal("new", _server.Text("/to/c/x"));
    }

    [Theory]
    [InlineData(ConflictResolution.Skip, TransferState.Skipped, "old", null)]
    [InlineData(ConflictResolution.Cancel, TransferState.Cancelled, "old", null)]
    [InlineData(ConflictResolution.Overwrite, TransferState.Completed, "new", null)]
    [InlineData(ConflictResolution.KeepBoth, TransferState.Completed, "old", "new")]
    public async Task A_taken_name_is_a_question(ConflictResolution answer, TransferState state, string original, string? second)
    {
        _folder.Write("A.txt", "old");
        _server.File("/data/a.txt", "new");
        await using var transfers = Manager(answer);

        var result = await CopyAsync(transfers, new(_server, "/data/a.txt", _local, _folder.Path));

        Assert.Equal(state, result.State);
        Assert.Equal((3L, 3L), (Assert.Single(_conflicts).Source.Size, _conflicts[0].Existing.Size));
        Assert.False(_conflicts[0].StoppingLosesExisting);
        Assert.Equal(original, File.ReadAllText(Directory.GetFiles(_folder.Path, "?.txt")[0]));
        Assert.Equal(second, File.Exists(_folder["a 2.txt"]) ? _folder.Read("a 2.txt") : null);
    }

    [Fact]
    public async Task One_answer_can_cover_the_queue()
    {
        foreach (var name in new[] { "a", "b", "c" })
        {
            _folder.Write(name, "old");
            _server.File($"/data/{name}", "new");
        }

        await using var transfers = Manager(ConflictResolution.Skip, forAll: true);
        var ids = new[] { "a", "b", "c" }.Select(name => transfers.Enqueue(new(_server, $"/data/{name}", _local, _folder.Path))).ToList();
        foreach (var id in ids)
        {
            Assert.Equal(TransferState.Skipped, (await transfers.WaitAsync(id))!.State);
        }

        Assert.Single(_conflicts);
    }

    [Fact]
    public async Task Without_someone_to_ask_a_taken_name_fails()
    {
        _folder.Write("a", "old");
        _server.File("/data/a", "new");
        await using var transfers = new TransferManager();

        var result = await CopyAsync(transfers, new(_server, "/data/a", _local, _folder.Path));

        Assert.Equal((TransferState.Failed, FileError.AlreadyExists), (result.State, result.Failure!.Error));
    }

    [Fact]
    public async Task A_copy_beside_itself_gets_a_number_and_a_folder_never_goes_into_itself()
    {
        _server.File("/data/a.txt", "x").Folder("/data/tree").Folder("/data/tree/sub");
        await using var transfers = new TransferManager();

        await CopyAsync(transfers, new(_server, "/data/a.txt", _server, "/data"));
        var into = await CopyAsync(transfers, new(_server, "/data/tree", _server, "/data/tree/sub"));

        Assert.Equal(("x", "x"), (_server.Text("/data/a.txt"), _server.Text("/data/a 2.txt")));
        Assert.Equal(TransferState.Failed, into.State);
    }

    [Fact]
    public async Task Two_run_at_a_time_and_both_keep_their_file()
    {
        _server.Hold = new TaskCompletionSource();
        _server.Folder("/more").File("/data/a", "1").File("/more/a", "2").File("/data/b", "3");
        await using var transfers = new TransferManager();
        var ids = new[] { "/data/a", "/more/a", "/data/b" }.Select(path => transfers.Enqueue(new(_server, path, _local, _folder.Path))).ToList();

        await UiThread.Until(() => _server.Reading == 2);
        Assert.Equal(TransferState.Queued, transfers.Transfers[2].State);
        transfers.Cancel(ids[2]);
        _server.Hold.SetResult();
        await transfers.WaitAsync(ids[0]);
        await transfers.WaitAsync(ids[1]);

        Assert.Equal((2, TransferState.Cancelled), (_server.MostReading, transfers.Transfers[2].State));
        Assert.Equal(["a", "a 2"], _folder.Everything());
        transfers.RemoveFinished();
        Assert.Empty(transfers.Transfers);
    }

    [Fact]
    public async Task Watchers_see_the_whole_life_of_a_transfer_and_an_end()
    {
        _server.File("/data/a", "x");
        var transfers = new TransferManager();
        List<TransferState> states = [];
        var watching = Task.Run(async () =>
        {
            await foreach (var progress in transfers.ReadUpdatesAsync())
            {
                states.Add(progress.State);
            }
        });
        await Task.Delay(50);

        await CopyAsync(transfers, new(_server, "/data/a", _local, _folder.Path));
        await transfers.DisposeAsync();
        await watching.WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal([TransferState.Queued, TransferState.Running, TransferState.Completed], states.Distinct());
    }

    [Fact]
    public async Task A_failure_belongs_to_one_transfer()
    {
        _server.File("/data/bad", "x").File("/data/good", "y").Broken.Add("/data/bad");
        await using var transfers = new TransferManager();

        var bad = await CopyAsync(transfers, new(_server, "/data/bad", _local, _folder.Path));
        var good = await CopyAsync(transfers, new(_server, "/data/good", _local, _folder.Path));

        Assert.Equal((TransferState.Failed, FileError.AccessDenied), (bad.State, bad.Failure!.Error));
        Assert.Equal(TransferState.Completed, good.State);
        Assert.Equal(["good"], _folder.Everything());
    }

    private TransferManager Manager(ConflictResolution answer, bool forAll = false) => new((conflict, _) =>
    {
        _conflicts.Add(conflict);
        return Task.FromResult(new ConflictDecision(answer, forAll));
    });

    private static async Task<TransferProgress> CopyAsync(TransferManager transfers, TransferRequest request) =>
        (await transfers.WaitAsync(transfers.Enqueue(request)).WaitAsync(TimeSpan.FromSeconds(10)))!;
}
