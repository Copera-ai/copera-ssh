using CoperaSSH.Ssh.Tests.Live;

namespace CoperaSSH.Sftp.Tests.Live;

/// <summary>An upload onto an existing file.</summary>
[Collection(nameof(LiveServers))]
public sealed class SftpOverwriteLiveTests : SftpLiveTestBase
{
    private const UnixFileMode Shared = UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.GroupRead | UnixFileMode.GroupWrite;

    private TransferConflict? _asked;

    [LiveFact]
    public async Task Cancelling_keeps_the_old_file_or_the_question_said_no()
    {
        var server = await OpenAsync();
        await using var transfers = await StartOverwritingAsync(server);

        transfers.CancelAll();

        Assert.Equal(TransferState.Cancelled, (await FinishAsync(transfers)).State);

        // On Windows the user was told so.
        Assert.Equal(OperatingSystem.IsWindows(), _asked!.StoppingLosesExisting);
        Assert.Equal(_asked.StoppingLosesExisting ? [] : ["file"], Remote.Everything());
        if (!_asked.StoppingLosesExisting)
        {
            Assert.Equal("the old file", Remote.Read("file"));
        }
    }

    [LiveFact]
    public async Task Losing_the_connection_keeps_the_old_file()
    {
        if (OperatingSystem.IsWindows())
        {
            return; // written directly, see the test above
        }

        var server = await OpenAsync();
        await using var transfers = await StartOverwritingAsync(server);

        await server.Connection.DisconnectAsync().WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(FileError.ConnectionLost, (await FinishAsync(transfers)).Failure!.Error);
        Assert.Equal("the old file", Remote.Read("file"));
    }

    [LiveFact]
    public async Task A_complete_upload_replaces_the_file_and_keeps_its_mode()
    {
        var server = await OpenAsync();
        MakeShared(Remote.Write("file", "the old file"));

        await WriteAsync(server, "file", "new");

        Assert.Equal("new", Remote.Read("file"));
        Assert.Equal(["file"], Remote.Everything());
        AssertShared("file");
    }

    [LiveFact]
    public async Task The_group_of_the_old_file_stays()
    {
        if (OperatingSystem.IsWindows())
        {
            return; // no POSIX groups
        }

        var server = await OpenAsync();
        Remote.Write("file", "the old file");
        var usual = (await server.FindAsync(At("file"), followLink: false, default))!.GroupId;
        var other = (await RunAsync("id", "-G")).Split(' ', StringSplitOptions.TrimEntries).FirstOrDefault(group => group != $"{usual}");
        if (other is null)
        {
            return; // this user is in one group only
        }

        await RunAsync("chgrp", other, Remote["file"]);

        await WriteAsync(server, "file", "new");

        var entry = (await server.FindAsync(At("file"), followLink: false, default))!;
        Assert.Equal((other, "new"), ($"{entry.GroupId}", Remote.Read("file")));
    }

    [LiveFact]
    public async Task A_link_stays_a_link_to_the_new_contents()
    {
        var server = await OpenAsync();
        var target = Path.GetFullPath(Remote.Write("folder/target", "the old file"));
        File.CreateSymbolicLink(Remote["link"], target);

        await WriteAsync(server, "link", "new");

        Assert.Equal(target, new FileInfo(Remote["link"]).LinkTarget);
        Assert.Equal("new", Remote.Read("folder/target"));
        Assert.Equal(["folder", "folder/target", "link"], Remote.Everything());
    }

    [LiveFact]
    public async Task A_read_only_file_is_not_replaced()
    {
        var server = await OpenAsync();
        var path = Remote.Write("file", "the old file");
        File.SetAttributes(path, FileAttributes.ReadOnly);

        var refused = await Assert.ThrowsAsync<FileException>(() => WriteAsync(server, "file", "new"));

        Assert.Equal(FileError.AccessDenied, refused.Error);
        Assert.Equal("the old file", Remote.Read("file"));
        Assert.Equal(["file"], Remote.Everything());
        File.SetAttributes(path, FileAttributes.Normal);
    }

    [LiveFact]
    public async Task A_private_file_on_a_Windows_server_stays_private()
    {
        if (!OperatingSystem.IsWindows())
        {
            return; // the mode says it all, see above
        }

        var server = await OpenAsync();
        var path = Remote.Write("file", "the old file");
        await IcaclsAsync(Remote.Path, "/grant", "*S-1-5-32-545:(OI)(CI)RX"); // what new files get: every user may read
        await IcaclsAsync(path, "/inheritance:r", "/grant:r", $"{Environment.UserName}:F");
        var before = await IcaclsAsync(path);

        await WriteAsync(server, "file", "new");

        Assert.Equal("new", Remote.Read("file"));
        Assert.Equal(before, await IcaclsAsync(path));
        Assert.Equal(["file"], Remote.Everything());
    }

    [LiveFact]
    public async Task A_folder_that_takes_no_new_files_still_allows_writing()
    {
        if (OperatingSystem.IsWindows())
        {
            return; // no POSIX permissions
        }

        var server = await OpenAsync();
        MakeShared(Remote.Write("folder/file", "the old file"));
        File.SetUnixFileMode(Remote["folder"], UnixFileMode.UserRead | UnixFileMode.UserExecute);
        try
        {
            Assert.False(await KeepsOldFileAsync(server, "folder/file"));
            await WriteAsync(server, "folder/file", "new");
        }
        finally
        {
            File.SetUnixFileMode(Remote["folder"], UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        }

        Assert.Equal("new", Remote.Read("folder/file"));
        AssertShared("folder/file");
    }

    [LiveFact]
    public async Task A_server_that_cannot_rename_over_a_file_still_allows_writing()
    {
        if (OperatingSystem.IsWindows())
        {
            return; // no such server there
        }

        var server = await OpenAsync(LiveServers.Real(port: LiveServers.NoRenameOver));
        MakeShared(Remote.Write("file", "the old file"));
        Assert.False(await KeepsOldFileAsync(server, "file"));

        await WriteAsync(server, "file", "new");

        Assert.Equal("new", Remote.Read("file"));
        Assert.Equal(["file"], Remote.Everything());
        AssertShared("file");
    }

    private static Task<string> IcaclsAsync(params string[] arguments) => RunAsync("icacls", arguments);

    private static async Task<string> RunAsync(string program, params string[] arguments)
    {
        using var process = System.Diagnostics.Process.Start(
            new System.Diagnostics.ProcessStartInfo(program, arguments) { RedirectStandardOutput = true })!;
        var output = await process.StandardOutput.ReadToEndAsync();
        await process.WaitForExitAsync();
        Assert.Equal(0, process.ExitCode);
        return output;
    }

    private static void MakeShared(string path)
    {
        if (!OperatingSystem.IsWindows())
        {
            File.SetUnixFileMode(path, Shared);
        }
    }

    private void AssertShared(string name)
    {
        if (!OperatingSystem.IsWindows())
        {
            Assert.Equal(Shared, File.GetUnixFileMode(Remote[name]));
        }
    }

    private async Task<bool> KeepsOldFileAsync(RemoteFileSystem server, string name) =>
        await server.KeepsOldFileAsync((await server.FindAsync(At(name), followLink: false, default))!, default);

    private async Task WriteAsync(RemoteFileSystem server, string name, string text)
    {
        using var input = new MemoryStream(System.Text.Encoding.UTF8.GetBytes(text));
        await server.WriteAsync(At(name), input, permissions: null, default);
    }

    /// <summary>A big upload onto a small file, well under way.</summary>
    private async Task<TransferManager> StartOverwritingAsync(RemoteFileSystem server)
    {
        Remote.Write("file", "the old file");
        await File.WriteAllBytesAsync(Here["file"], new byte[300_000_000]);
        var transfers = new TransferManager((conflict, _) =>
        {
            _asked = conflict;
            return Task.FromResult(new ConflictDecision(ConflictResolution.Overwrite));
        });
        transfers.Enqueue(new(Local, Here["file"], server, At()));
        await UiThread.Until(() => transfers.Transfers[0].BytesDone > 1_000_000);
        return transfers;
    }

    private static async Task<TransferProgress> FinishAsync(TransferManager transfers) =>
        (await transfers.WaitAsync(transfers.Transfers[0].Id).WaitAsync(TimeSpan.FromSeconds(10)))!;
}
