using System.Diagnostics;
using System.Security.Cryptography;
using CoperaSSH.Ssh.Tests.Live;

namespace CoperaSSH.Sftp.Tests.Live;

/// <summary>Copies that would destroy or lose data without a word.</summary>
[Collection(nameof(LiveServers))]
public sealed class SftpSafetyLiveTests : SftpLiveTestBase
{
    private const int Size = 3_000_003;

    private TransferManager Overwriting { get; } = new((_, _) => Task.FromResult(new ConflictDecision(ConflictResolution.Overwrite)));

    [LiveFact]
    public async Task A_file_copied_onto_itself_stays_whole_where_it_is_replaced()
    {
        if (OperatingSystem.IsWindows())
        {
            return; // always written directly
        }

        var (left, right) = (await OpenAsync(), await OpenAsync());
        var (data, _) = await MakeAsync("precious");

        await CompleteAsync(Overwriting, new(left, At("precious"), right, At()));
        Assert.Equal(data, await File.ReadAllBytesAsync(Remote["precious"]));

        await CompleteAsync(Overwriting, new(Local, Path.GetFullPath(Remote["precious"]), right, At()));
        Assert.Equal(data, await File.ReadAllBytesAsync(Remote["precious"]));
        Assert.Equal(["precious"], Remote.Everything());
    }

    [LiveFact]
    public async Task A_file_of_this_PC_is_not_written_over_itself_through_a_server_on_it()
    {
        var server = await OpenDirectAsync();
        var (data, time) = await MakeAsync("precious", 30_000_003);

        await AssertRefusedAsync(new(Local, Path.GetFullPath(Remote["precious"]), server, At()));

        Assert.Equal(data, await File.ReadAllBytesAsync(Remote["precious"]));
        Assert.Equal(time, File.GetLastWriteTimeUtc(Remote["precious"]));
    }

    [LiveFact]
    public async Task A_twin_of_a_local_file_is_written_over()
    {
        var server = await OpenDirectAsync();
        var (data, time) = await MakeAsync("from/twin");
        await MakeAsync("to/twin");

        await CompleteAsync(Overwriting, new(Local, Path.GetFullPath(Remote["from/twin"]), server, At("to")));

        Assert.Equal(data, await File.ReadAllBytesAsync(Remote["to/twin"]));
        Assert.Equal((time, time), (File.GetLastWriteTimeUtc(Remote["from/twin"]), File.GetLastWriteTimeUtc(Remote["to/twin"])));
    }

    [LiveFact]
    public async Task Tests_of_one_file_at_the_same_time_do_not_mislead_each_other()
    {
        var servers = await Task.WhenAll(Enumerable.Range(0, 4).Select(_ => OpenDirectAsync()));
        var (_, time) = await MakeAsync("from/twin");
        await MakeAsync("to/twin");

        for (var round = 0; round < 10; round++)
        {
            var answers = await Task.WhenAll(servers.Select((server, index) =>
                server.IsSameFileAsync(At("to/twin"), servers[0], At(index % 2 == 0 ? "to/twin" : "from/twin"), default)));
            Assert.Equal([true, false, true, false], answers);
            Assert.Equal(time, File.GetLastWriteTimeUtc(Remote["to/twin"]));
        }
    }

    [LiveFact]
    public async Task A_file_another_transfer_is_writing_is_not_written_over_itself()
    {
        var (left, right) = (await OpenAsync(), await OpenDirectAsync());
        var (twin, _) = await MakeAsync("from/deep/file", 30_000_003);
        var (mine, _) = await MakeAsync("to/deep/file", 30_000_003);

        // Both write to/deep/file: one a twin, the other the file itself.
        var first = Overwriting.Enqueue(new(left, At("from/deep"), right, At("to")));
        await UiThread.Until(() => Overwriting.Transfers[0].BytesDone > 0);
        await AssertRefusedAsync(new(left, At("to/deep/file"), right, At("to/deep")));

        Assert.Equal(TransferState.Completed, (await Overwriting.WaitAsync(first).WaitAsync(TimeSpan.FromSeconds(60)))!.State);
        Assert.NotEqual(mine, twin);
        Assert.Equal(twin, await File.ReadAllBytesAsync(Remote["to/deep/file"]));
    }

    [LiveFact]
    public async Task A_file_of_this_PC_downloaded_onto_itself_stays_whole()
    {
        var server = await OpenDirectAsync();
        var (data, _) = await MakeAsync("precious", 30_000_003);

        await CompleteAsync(Overwriting, new(server, At("precious"), Local, Path.GetFullPath(Remote.Path)));

        Assert.Equal(data, await File.ReadAllBytesAsync(Remote["precious"]));
        Assert.Equal(["precious"], Remote.Everything());
    }

    [LiveTheory]
    [InlineData("the same path", true)]
    [InlineData("the same path", false)]
    [InlineData("another path", true)]
    [InlineData("another path", false)]
    public async Task A_second_writer_of_a_file_waits_for_the_first(string kind, bool exists)
    {
        var (one, two) = (await OpenDirectAsync(), await OpenDirectAsync());
        Remote.Write("real/other", "");
        if (exists)
        {
            Remote.Write("real/file", "the old file");
        }

        var path = At("real/file");
        if (kind == "another path")
        {
            // Windows' server does not say where a link leads, but there upper and lower case are the same.
            if (OperatingSystem.IsWindows())
            {
                path = At("REAL/FILE");
            }
            else
            {
                Directory.CreateSymbolicLink(Remote["link"], Path.GetFullPath(Remote["real"]));
                path = At("link/file");
            }
        }

        var slow = new System.IO.Pipelines.Pipe();
        await slow.Writer.WriteAsync("first "u8.ToArray());
        var first = one.WriteAsync(At("real/file"), slow.Reader.AsStream(), permissions: null, default);
        await UiThread.Until(() => File.Exists(Remote["real/file"]) && new FileInfo(Remote["real/file"]).Length != 12);
        using var input = new MemoryStream("second"u8.ToArray());
        var second = two.WriteAsync(path, input, permissions: null, default);

        await Task.Delay(500);
        Assert.False(second.IsCompleted);
        Assert.Equal(0, input.Position);

        await slow.Writer.WriteAsync(new byte[100_000]);
        await slow.Writer.CompleteAsync();
        await Task.WhenAll(first, second).WaitAsync(TimeSpan.FromSeconds(20));
        Assert.Equal("second", Remote.Read("real/file"));
    }

    [LiveFact]
    public async Task A_link_back_to_the_source_is_replaced_in_a_folder()
    {
        var (left, right) = (await OpenAsync(), await OpenDirectAsync());
        var (data, _) = await MakeAsync("from/site/a");
        await MakeAsync("from/site/b");
        Remote.Write("to/site/old", "");
        File.CreateSymbolicLink(Remote["to/site/a"], Path.GetFullPath(Remote["from/site/a"]));

        await CompleteAsync(Overwriting, new(left, At("from/site"), right, At("to")));

        Assert.Null(new FileInfo(Remote["to/site/a"]).LinkTarget);
        Assert.Equal(data, await File.ReadAllBytesAsync(Remote["to/site/a"]));
        Assert.Equal(data, await File.ReadAllBytesAsync(Remote["from/site/a"]));
        Assert.True(File.Exists(Remote["to/site/b"]));
    }

    [LiveFact]
    public async Task A_file_is_not_written_over_itself_from_the_other_pane()
    {
        var (left, right) = (await OpenAsync(), await OpenDirectAsync());
        var (data, time) = await MakeAsync("precious");

        await AssertRefusedAsync(new(left, At("precious"), right, At()));

        Assert.Equal(data, await File.ReadAllBytesAsync(Remote["precious"]));
        Assert.Equal(time, File.GetLastWriteTimeUtc(Remote["precious"]));
        Assert.Equal(["precious"], Remote.Everything());
    }

    [LiveTheory]
    [InlineData("folder link")]
    [InlineData("file link")]
    [InlineData("hard link")]
    public async Task Another_path_to_the_same_file_is_recognised(string kind)
    {
        var (left, right) = (await OpenAsync(), await OpenDirectAsync());
        var (data, _) = await MakeAsync("real/precious");
        switch (kind)
        {
            case "folder link":
                Directory.CreateSymbolicLink(Remote["other"], Remote["real"]);
                break;
            case "file link":
                Directory.CreateDirectory(Remote["other"]);
                File.CreateSymbolicLink(Remote["other/precious"], Path.GetFullPath(Remote["real/precious"]));
                break;
            default:
                Directory.CreateDirectory(Remote["other"]);
                await LinkAsync(Remote["real/precious"], Remote["other/precious"]);
                break;
        }

        await AssertRefusedAsync(new(left, At("other/precious"), right, At("real")));
        await AssertRefusedAsync(new(right, At("other/precious"), right, At("real")));

        Assert.Equal(data, await File.ReadAllBytesAsync(Remote["real/precious"]));
    }

    [LiveFact]
    public async Task A_link_to_another_file_can_be_copied()
    {
        var (left, right) = (await OpenAsync(), await OpenAsync());
        var (data, _) = await MakeAsync("real");
        await MakeAsync("to/link", 10);
        File.CreateSymbolicLink(Remote["link"], Path.GetFullPath(Remote["real"]));

        var result = await RunAsync(new(left, At("link"), right, At("to")));

        Assert.True(result.State == TransferState.Completed, $"{result.Failure}");
        Assert.Equal(data, await File.ReadAllBytesAsync(Remote["to/link"]));
    }

    [LiveFact]
    public async Task A_folder_is_not_copied_onto_itself()
    {
        var (left, right) = (await OpenAsync(), await OpenDirectAsync());
        foreach (var index in Enumerable.Range(0, 20))
        {
            await MakeAsync($"site/{index}", 200_000);
        }

        await AssertRefusedAsync(new(left, At("site"), right, At()));

        Assert.All(Directory.GetFiles(Remote["site"]), file => Assert.Equal(200_000, new FileInfo(file).Length));
        Assert.Equal(21, Remote.Everything().Length);
    }

    [LiveFact]
    public async Task A_twin_with_the_same_size_and_time_is_another_file()
    {
        var (left, right) = (await OpenAsync(), await OpenDirectAsync());
        var (data, time) = await MakeAsync("from/twin");
        await MakeAsync("to/twin");

        var result = await RunAsync(new(left, At("from/twin"), right, At("to")));

        Assert.True(result.State == TransferState.Completed, $"{result.Failure}");
        Assert.Equal(data, await File.ReadAllBytesAsync(Remote["to/twin"]));
        Assert.Equal((time, time), (File.GetLastWriteTimeUtc(Remote["from/twin"]), File.GetLastWriteTimeUtc(Remote["to/twin"])));
    }

    [LiveFact]
    public async Task A_folder_on_the_server_gives_way_only_to_a_complete_file()
    {
        var server = await OpenAsync();
        Remote.Write("work/a/b.txt", "old");
        await File.WriteAllBytesAsync(Here["work"], new byte[300_000_000]);

        var id = Overwriting.Enqueue(new(Local, Here["work"], server, At()));
        await UiThread.Until(() => Overwriting.Transfers[0].BytesDone > 1_000_000);
        Overwriting.Cancel(id);
        Assert.Equal(TransferState.Cancelled, (await Overwriting.WaitAsync(id).WaitAsync(TimeSpan.FromSeconds(10)))!.State);
        Assert.Equal(["work", "work/a", "work/a/b.txt"], Remote.Everything());

        await File.WriteAllTextAsync(Here["work"], "new");
        Assert.Equal(TransferState.Completed, (await RunAsync(new(Local, Here["work"], server, At()))).State);
        Assert.Equal(["work"], Remote.Everything());
        Assert.Equal("new", Remote.Read("work"));
    }

    [LiveFact]
    public async Task A_download_that_ends_early_fails_and_keeps_the_old_file()
    {
        if (!LiveServers.HasPython)
        {
            return; // needs a server that lies
        }

        var server = await OpenAsync(Lying(LiveServers.EarlyEnd));
        await MakeAsync("file");
        Here.Write("file", "the old file");

        var result = await RunAsync(new(server, At("file"), Local, Here.Path));

        Assert.Equal(TransferState.Failed, result.State);
        Assert.Contains("500000 of the 3000003", result.Failure!.Message, StringComparison.Ordinal);
        Assert.Equal("the old file", Here.Read("file"));
        Assert.Equal(["file"], Here.Everything());
    }

    [LiveFact]
    public async Task Files_in_sys_may_hold_less_than_they_say()
    {
        if (!LiveServers.HasPython)
        {
            return; // needs a server that shows such files
        }

        var server = await OpenAsync(Lying(LiveServers.SaysMore));

        await CompleteAsync(Overwriting, new(server, "/sys/value", Local, Here.Path));
        Assert.Equal("1500\n", Here.Read("value"));

        var elsewhere = await RunAsync(new(server, "/home/value", Local, Here.Path));
        Assert.Equal(TransferState.Failed, elsewhere.State);
        Assert.Equal("1500\n", Here.Read("value"));
    }

    [LiveFact]
    public async Task An_upload_the_server_did_not_store_whole_keeps_the_old_file()
    {
        if (!LiveServers.HasPython)
        {
            return; // needs a server that lies
        }

        var server = await OpenAsync(Lying(LiveServers.SilentlyFull));
        Remote.Write("file", "the old file");
        await File.WriteAllBytesAsync(Here["file"], new byte[Size]);

        var result = await RunAsync(new(Local, Here["file"], server, At()));

        Assert.Equal(TransferState.Failed, result.State);
        Assert.Contains("500000 of the 3000003", result.Failure!.Message, StringComparison.Ordinal);
        Assert.Equal("the old file", Remote.Read("file"));
        Assert.Equal(["file"], Remote.Everything());
    }

    [LiveFact]
    public async Task Files_listed_without_a_type_are_looked_up()
    {
        if (!LiveServers.HasPython)
        {
            return; // needs a server that lists so
        }

        var server = await OpenAsync(Lying(LiveServers.NoTypes));
        Remote.Write("tree/a", "1");
        Remote.Write("tree/deep/b", "2");
        File.CreateSymbolicLink(Remote["tree/link"], Remote["tree/a"]);

        var result = await RunAsync(new(server, At("tree"), Local, Here.Path));

        Assert.Equal((TransferState.Completed, 2), (result.State, result.FilesDone));
        Assert.Equal(["tree", "tree/a", "tree/deep", "tree/deep/b"], Here.Everything());
        Assert.Equal(["link"], result.Notes.SkippedLinks);
    }

    [LiveTheory]
    [InlineData("link", true)]
    [InlineData("locked-link", false)]
    [InlineData("locked-folder", false)]
    public async Task A_server_that_hides_links_loses_nothing_behind_them(string name, bool isDeleted)
    {
        if (!LiveServers.HasPython)
        {
            return; // needs such a server
        }

        var server = await OpenAsync(Lying(LiveServers.OldWindows));
        Remote.Write("tree/deep/file", "");
        Remote.Write("outside/precious", "");
        if (name.EndsWith("link", StringComparison.Ordinal))
        {
            Directory.CreateSymbolicLink(Remote[$"tree/deep/{name}"], Remote["outside"]);
        }
        else
        {
            Remote.Write($"tree/deep/{name}/kept", "");
        }

        var tree = (await server.FindAsync(At("tree"), followLink: false, default))!;
        var failure = await Record.ExceptionAsync(() => server.DeleteAsync(tree, default));

        Assert.True(server.MayHideLinks);
        Assert.Equal(isDeleted, !Directory.Exists(Remote["tree"]));
        Assert.True(File.Exists(Remote["outside/precious"]));
        if (!isDeleted)
        {
            Assert.Equal(FileError.AccessDenied, Assert.IsType<FileException>(failure).Error);
            Assert.NotEmpty(Directory.GetFiles(Remote[$"tree/deep/{name}"]));
        }
    }

    [LiveFact]
    public async Task A_name_listed_twice_is_one_entry()
    {
        if (!LiveServers.HasPython)
        {
            return; // needs a server that lists so
        }

        var server = await OpenAsync(Lying(LiveServers.Twice));
        Remote.Write("tree/a", "1");
        Remote.Write("tree/deep/b", "2");

        Assert.Equal(["a", "deep"], (await server.ListAsync(At("tree"), default)).Select(entry => entry.Name).Order(StringComparer.Ordinal));
    }

    /// <summary>To a server that writes over a file instead of replacing it.</summary>
    private Task<RemoteFileSystem> OpenDirectAsync() =>
        OpenAsync(LiveServers.Real(port: OperatingSystem.IsWindows() ? LiveServers.OpenSsh : LiveServers.NoRenameOver));

    private static Ssh.ConnectionRequest Lying(int port) =>
        LiveServers.Fake("pw", new FakePrompts(), port) with { Password = LiveServers.Password };

    private static async Task LinkAsync(string existing, string link)
    {
        var (program, arguments) = OperatingSystem.IsWindows()
            ? ("cmd", new[] { "/c", "mklink", "/H", Path.GetFullPath(link), Path.GetFullPath(existing) })
            : ("ln", [existing, link]);
        using var process = Process.Start(new ProcessStartInfo(program, arguments) { RedirectStandardOutput = true })!;
        await process.WaitForExitAsync();
        Assert.Equal(0, process.ExitCode);
    }

    /// <summary>Random contents, but always the same time.</summary>
    private async Task<(byte[] Data, DateTime Time)> MakeAsync(string name, int size = Size)
    {
        var data = RandomNumberGenerator.GetBytes(size);
        await File.WriteAllBytesAsync(Remote.Write(name, ""), data);
        var time = new DateTime(2024, 5, 6, 7, 8, 9, DateTimeKind.Utc);
        File.SetLastWriteTimeUtc(Remote[name], time);
        return (data, time);
    }

    private async Task AssertRefusedAsync(TransferRequest request)
    {
        var result = await RunAsync(request);
        Assert.Equal(TransferState.Failed, result.State);
        Assert.Contains("same file on both sides", result.Failure!.Message, StringComparison.Ordinal);
    }

    private async Task<TransferProgress> RunAsync(TransferRequest request) =>
        (await Overwriting.WaitAsync(Overwriting.Enqueue(request)).WaitAsync(TimeSpan.FromSeconds(60)))!;
}
