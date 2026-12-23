using System.Security.Cryptography;
using CoperaSSH.Ssh;
using CoperaSSH.Ssh.Tests.Live;

namespace CoperaSSH.Sftp.Tests.Live;

[Collection(nameof(LiveServers))]
public sealed class SftpLiveTests : SftpLiveTestBase
{
    [LiveFact]
    public async Task Links_are_listed_renamed_and_deleted_themselves()
    {
        var server = await OpenAsync();
        Remote.Write("target.txt", "keep");
        Remote.Write("folder/inside.txt", "keep");
        File.CreateSymbolicLink(Remote["file-link"], Remote["target.txt"]);
        Directory.CreateSymbolicLink(Remote["folder-link"], Remote["folder"]);
        File.CreateSymbolicLink(Remote["dangling"], Remote["nowhere"]);

        var entries = (await server.ListAsync(At(), default)).ToDictionary(entry => entry.Name);
        // Windows' OpenSSH does not tell where a link leads.
        Assert.Equal((FileKind.Link, false, OperatingSystem.IsWindows() ? null : At("target.txt")), Link(entries["file-link"]));
        Assert.Equal((FileKind.Link, true, OperatingSystem.IsWindows() ? null : At("folder")), Link(entries["folder-link"]));
        Assert.Equal("inside.txt", Assert.Single(await server.ListAsync(At("folder-link"), default)).Name);
        Assert.Equal(FileKind.Link, entries["dangling"].Kind);
        Assert.Equal(FileKind.Link, (await server.FindAsync(At("file-link"), followLink: false, default))!.Kind);
        var followed = (await server.FindAsync(At("file-link"), followLink: true, default))!;
        Assert.Equal((FileKind.File, 4L), (followed.Kind, followed.Size));
        Assert.Equal(FileKind.Directory, (await server.FindAsync(At("folder-link"), followLink: true, default))!.Kind);

        await server.RenameAsync(entries["file-link"], "renamed", default);
        Assert.Equal(Remote["target.txt"], new FileInfo(Remote["renamed"]).LinkTarget);
        await server.DeleteAsync((await server.FindAsync(At("renamed"), followLink: false, default))!, default);
        await server.DeleteAsync(entries["dangling"], default);
        await server.DeleteAsync(entries["folder-link"], default);

        Assert.Equal(["folder", "folder/inside.txt", "target.txt"], Remote.Everything());
    }

    [LiveFact]
    public async Task Deleting_a_folder_stops_at_links()
    {
        var server = await OpenAsync();
        Remote.Write("outside/keep.txt", "keep");
        Remote.Write("doomed/a/b/c.txt", "x");
        Directory.CreateSymbolicLink(Remote["doomed/a/link"], Remote["outside"]);

        var doomed = (await server.FindAsync(At("doomed"), followLink: false, default))!;
        await server.DeleteAsync(doomed, default);

        Assert.Equal(["outside", "outside/keep.txt"], Remote.Everything());
    }

    [LiveFact]
    public async Task Folders_and_permissions_change()
    {
        var server = await OpenAsync();
        Remote.Write("a", "1");
        Remote.Write("b", "2");

        await server.CreateDirectoryAsync(At("new"), default);
        await server.SetPermissionsAsync(At("a"), new PermissionMode(0b110_100_000), default);
        var entry = (await server.FindAsync(At("a"), followLink: false, default))!;
        var taken = await Assert.ThrowsAsync<FileException>(() => server.RenameAsync(entry, "b", default));
        var missing = await Assert.ThrowsAsync<FileException>(() => server.ListAsync(At("missing"), default));
        var again = await Assert.ThrowsAsync<FileException>(() => server.CreateDirectoryAsync(At("new"), default));

        if (!OperatingSystem.IsWindows())
        {
            Assert.Equal("-rw-r-----", entry.PermissionsText);
        }

        Assert.Equal((FileError.AlreadyExists, FileError.NotFound), (taken.Error, missing.Error));
        Assert.Contains(again.Error, new[] { FileError.AlreadyExists, FileError.Other });
        Assert.Equal(["a", "b", "new"], Remote.Everything());
        Assert.Equal(At(), await server.CanonicalizeAsync(At("new/.."), default));
        Assert.Equal(await server.GetHomeAsync(default), await server.CanonicalizeAsync("~", default));
    }

    [LiveFact]
    public async Task A_big_file_goes_up_across_and_down_unchanged()
    {
        var (first, second) = (await OpenAsync(), await OpenAsync(LiveServers.HasPython
            ? LiveServers.Fake("key", new FakePrompts()) with { Identity = LiveServers.Identity("ed25519") }
            : null));
        var data = RandomNumberGenerator.GetBytes(20_000_003);
        await File.WriteAllBytesAsync(Here["big.bin"], data);
        var time = new DateTime(2020, 2, 3, 4, 5, 6, DateTimeKind.Utc);
        File.SetLastWriteTimeUtc(Here["big.bin"], time);
        foreach (var folder in new[] { "one", "two" })
        {
            Directory.CreateDirectory(Remote[folder]);
        }

        Directory.CreateDirectory(Here["back"]);
        await using var transfers = new TransferManager();

        await CompleteAsync(transfers, new(Local, Here["big.bin"], first, At("one")));
        await CompleteAsync(transfers, new(first, At("one/big.bin"), second, At("two")));
        await CompleteAsync(transfers, new(second, At("two/big.bin"), Local, Here["back"]));

        Assert.Equal(SHA256.HashData(data), SHA256.HashData(await File.ReadAllBytesAsync(Here["back/big.bin"])));
        Assert.Equal((time, time), (File.GetLastWriteTimeUtc(Remote["one/big.bin"]), File.GetLastWriteTimeUtc(Here["back/big.bin"])));
    }

    [LiveFact]
    public async Task A_folder_with_names_Windows_refuses_comes_down_safely()
    {
        if (OperatingSystem.IsWindows())
        {
            return; // a Windows server cannot hold such names
        }

        var server = await OpenAsync();
        Remote.Write("tree/a:b.txt", "1");
        Remote.Write("tree/..\\..\\evil", "2");
        Remote.Write("tree/aux", "3");
        Remote.Write("tree/deep/dot.", "4");
        Directory.CreateDirectory(Here["chosen"]);
        await using var transfers = new TransferManager();

        var result = await CompleteAsync(transfers, new(server, At("tree"), Local, Here["chosen"]));

        Assert.Equal(
            [
                "chosen", "chosen/tree", "chosen/tree/.._.._evil", "chosen/tree/a_b.txt", "chosen/tree/aux_", "chosen/tree/deep",
                "chosen/tree/deep/dot_",
            ],
            Here.Everything());
        Assert.Equal(4, result.Notes.Renamed.Count);
    }

    [LiveFact]
    public async Task Cancelling_leaves_no_part_and_a_working_connection()
    {
        var server = await OpenAsync();
        await File.WriteAllBytesAsync(Here["up.bin"], new byte[300_000_000]);
        await File.WriteAllBytesAsync(Remote["down.bin"], new byte[300_000_000]);
        await using var transfers = new TransferManager();

        var up = transfers.Enqueue(new(Local, Here["up.bin"], server, At()));
        var down = transfers.Enqueue(new(server, At("down.bin"), Local, Here.Path));
        await UiThread.Until(() => transfers.Transfers.All(transfer => transfer.BytesDone > 1_000_000));
        transfers.CancelAll();

        Assert.Equal(TransferState.Cancelled, (await transfers.WaitAsync(up).WaitAsync(TimeSpan.FromSeconds(10)))!.State);
        Assert.Equal(TransferState.Cancelled, (await transfers.WaitAsync(down).WaitAsync(TimeSpan.FromSeconds(10)))!.State);
        Assert.Equal(["down.bin"], Remote.Everything());
        Assert.Equal(["up.bin"], Here.Everything());
        Assert.Single(await server.ListAsync(At(), default));
    }

    [LiveFact]
    public async Task A_lost_connection_fails_the_transfers_and_cleans_upHere()
    {
        var server = await OpenAsync();
        await File.WriteAllBytesAsync(Here["up.bin"], new byte[300_000_000]);
        await File.WriteAllBytesAsync(Remote["down.bin"], new byte[300_000_000]);
        await using var transfers = new TransferManager();

        transfers.Enqueue(new(Local, Here["up.bin"], server, At()));
        transfers.Enqueue(new(server, At("down.bin"), Local, Here.Path));
        await UiThread.Until(() => transfers.Transfers.All(transfer => transfer.BytesDone > 1_000_000));
        await server.Connection.DisconnectAsync().WaitAsync(TimeSpan.FromSeconds(5));

        foreach (var transfer in transfers.Transfers)
        {
            var result = (await transfers.WaitAsync(transfer.Id).WaitAsync(TimeSpan.FromSeconds(3)))!;
            Assert.Equal((TransferState.Failed, FileError.ConnectionLost), (result.State, result.Failure!.Error));
        }

        Assert.Equal(["up.bin"], Here.Everything());
        Assert.Equal(FileError.ConnectionLost, Assert.Throws<FileException>(() => RemoteFileSystem.Open(server.Connection)).Error);
    }

    [LiveFact]
    public async Task A_private_file_stays_private()
    {
        if (OperatingSystem.IsWindows())
        {
            return; // no POSIX permissions to copy
        }

        var server = await OpenAsync();
        File.SetUnixFileMode(Here.Write("secret", "x"), UnixFileMode.UserRead);
        await using var transfers = new TransferManager();

        await CompleteAsync(transfers, new(Local, Here["secret"], server, At()));

        Assert.Equal(UnixFileMode.UserRead, File.GetUnixFileMode(Remote["secret"]));
        Assert.Equal("x", Remote.Read("secret"));
    }

    private static (FileKind Kind, bool IsNavigable, string? Target) Link(FileEntry entry) =>
        (entry.Kind, entry.IsNavigable, entry.LinkTarget);
}
