using System.Diagnostics;
using CoperaSSH.Ssh;
using CoperaSSH.Ssh.Tests.Live;
using Renci.SshNet.Sftp;

namespace CoperaSSH.Sftp.Tests.Live;

/// <summary>Nothing that is copied or deleted may follow a link out of its folder. Windows also has junctions, which its server lists as folders.</summary>
[Collection(nameof(LiveServers))]
public sealed class SftpLinkLiveTests : SftpLiveTestBase
{
    private TransferManager Overwriting { get; } = new((_, _) => Task.FromResult(new ConflictDecision(ConflictResolution.Overwrite)));

    [LiveTheory]
    [InlineData(false, "work")]
    [InlineData(false, "work/deep/link")]
    [InlineData(true, "work")]
    [InlineData(true, "work/deep/link")]
    public async Task Deleting_takes_the_link_and_not_what_it_leads_to(bool junction, string delete)
    {
        if (junction && !OperatingSystem.IsWindows())
        {
            return; // no junctions
        }

        var server = await OpenAsync();
        Remote.Write("outside/precious", "years of work");
        Remote.Write("work/deep/a", "1");
        await LinkFolderAsync("work/deep/link", "outside", junction);

        await server.DeleteAsync((await server.FindAsync(At(delete), followLink: false, default))!, default);

        string[] kept = delete == "work" ? [] : ["work", "work/deep", "work/deep/a"];
        Assert.Equal(["outside", "outside/precious", .. kept], Remote.Everything());
    }

    [LiveTheory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task A_file_that_replaces_a_folder_keeps_what_its_links_lead_to(bool junction)
    {
        if (junction && !OperatingSystem.IsWindows())
        {
            return; // no junctions
        }

        var server = await OpenAsync();
        Remote.Write("outside/precious", "years of work");
        Remote.Write("to/work/a", "1");
        await LinkFolderAsync("to/work/link", "outside", junction);

        await CompleteAsync(Overwriting, new(Local, Here.Write("work", "new"), server, At("to")));

        Assert.Equal(["outside", "outside/precious", "to", "to/work"], Remote.Everything());
    }

    [LiveTheory]
    [InlineData("sub", false)]
    [InlineData("Sub", false)]
    [InlineData("sub", true)]
    [InlineData("Sub", true)]
    public async Task Merging_does_not_write_through_a_folder_link(string link, bool junction)
    {
        if (junction && !OperatingSystem.IsWindows())
        {
            return; // no junctions
        }

        var server = await OpenAsync();
        Directory.CreateDirectory(Remote["outside"]);
        Directory.CreateDirectory(Remote["to/site"]);
        await LinkFolderAsync($"to/site/{link}", "outside", junction);
        Here.Write("site/sub/x", "new");

        await RunAsync(new(Local, Here["site"], server, At("to")));

        Assert.Empty(Directory.GetFileSystemEntries(Remote["outside"]));
    }

    [LiveTheory]
    [InlineData("f", true)]
    [InlineData("F", true)]
    [InlineData("f", false)]
    [InlineData("F", false)]
    public async Task Uploading_does_not_write_through_a_file_link(string link, bool inFolder)
    {
        var server = await OpenAsync();
        Remote.Write("outside/secret", "theirs");
        Directory.CreateDirectory(Remote["to/site"]);
        File.CreateSymbolicLink(Remote[$"to/site/{link}"], Path.GetFullPath(Remote["outside/secret"]));
        Here.Write("site/f", "new");

        await CompleteAsync(Overwriting, inFolder
            ? new(Local, Here["site"], server, At("to"))
            : new(Local, Here["site/f"], server, At("to/site")));

        Assert.Equal("theirs", Remote.Read("outside/secret"));
        Assert.Equal("new", Remote.Read("to/site/f"));
        Assert.Null(new FileInfo(Remote["to/site/f"]).LinkTarget);
    }

    [LiveTheory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Uploading_does_not_write_through_a_link_that_leads_nowhere_yet(bool inFolder)
    {
        var server = await OpenAsync();
        Directory.CreateDirectory(Remote["outside"]);
        Directory.CreateDirectory(Remote["to/site"]);
        File.CreateSymbolicLink(Remote["to/site/f"], Path.GetFullPath(Remote["outside/new"]));
        Here.Write("site/f", "new");

        await CompleteAsync(Overwriting, inFolder
            ? new(Local, Here["site"], server, At("to"))
            : new(Local, Here["site/f"], server, At("to/site")));

        Assert.Empty(Directory.GetFileSystemEntries(Remote["outside"]));
        Assert.Equal("new", Remote.Read("to/site/f"));
    }

    /// <summary>One that may not be removed is no reason to go into it.</summary>
    [LiveTheory]
    [InlineData("junction", "work")]
    [InlineData("junction", "work/deep/item")]
    [InlineData("folder", "work")]
    [InlineData("folder", "work/deep/item")]
    public async Task What_may_not_be_deleted_is_not_emptied(string kind, string delete)
    {
        if (kind == "junction" && !OperatingSystem.IsWindows())
        {
            return; // no junctions
        }

        var server = await OpenAsync();
        Remote.Write("outside/precious", "years of work");
        Directory.CreateDirectory(Remote["work/deep"]);
        if (kind == "junction")
        {
            await LinkFolderAsync("work/deep/item", "outside", junction: true);
        }
        else
        {
            Remote.Write("work/deep/item/precious", "years of work");
        }

        await LockAsync(on: true);
        FileException failure;
        try
        {
            var entry = (await server.FindAsync(At(delete), followLink: false, default))!;
            failure = await Assert.ThrowsAsync<FileException>(() => server.DeleteAsync(entry, default));
        }
        finally
        {
            await LockAsync(on: false);
        }

        Assert.Equal(FileError.AccessDenied, failure.Error);
        Assert.Contains("work/deep/item", failure.Message, StringComparison.Ordinal);
        Assert.Equal("years of work", Remote.Read("outside/precious"));
        Assert.Equal("years of work", Remote.Read("work/deep/item/precious"));

        async Task LockAsync(bool on)
        {
            if (!OperatingSystem.IsWindows())
            {
                File.SetUnixFileMode(Remote["work/deep"], UnixFileMode.UserRead | UnixFileMode.UserExecute | (on ? 0 : UnixFileMode.UserWrite));
                return;
            }

            // Deleting needs one of two rights: on the item, or on its folder.
            var (item, folder) = (Path.GetFullPath(Remote["work/deep/item"]), Path.GetFullPath(Remote["work/deep"]));
            await StartAsync("icacls", on ? [item, "/deny", $"{Environment.UserName}:(DE)", "/L"] : [item, "/remove:d", Environment.UserName, "/L"]);
            await StartAsync("icacls", on ? [folder, "/deny", $"{Environment.UserName}:(DC)"] : [folder, "/remove:d", Environment.UserName]);
        }
    }

    [LiveFact]
    public async Task Merging_warns_only_when_junctions_cannot_be_told()
    {
        var server = await OpenAsync();
        Directory.CreateDirectory(Remote["to/site"]);
        Here.Write("site/x", "new");

        await RunAsync(new(Local, Here["site"], server, At("to")));

        Assert.False(server.MayHideLinks); // a Unix server, or OpenSSH for Windows 9.5
    }

    [LiveFact]
    public async Task A_plain_file_with_other_case_is_no_link()
    {
        var server = await OpenAsync();
        Remote.Write("to/site/F", "old");
        Here.Write("site/f", "new");

        await CompleteAsync(Overwriting, new(Local, Here["site"], server, At("to")));

        Assert.Equal("new", Remote.Read("to/site/f"));
        Assert.Equal(File.Exists(Remote["to/SITE"]) || Directory.Exists(Remote["to/SITE"]) ? 1 : 2, Directory.GetFiles(Remote["to/site"]).Length);
    }

    [LiveTheory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task A_folder_link_is_listed_as_a_link_that_opens_and_is_not_downloaded(bool junction)
    {
        if (junction && !OperatingSystem.IsWindows())
        {
            return; // no junctions
        }

        var server = await OpenAsync();
        Remote.Write("private/key", "secret");
        foreach (var index in Enumerable.Range(0, 100))
        {
            Remote.Write($"site/{index}/x", "");
        }

        await LinkFolderAsync("site/link", "private", junction);

        var entries = await server.ListAsync(At("site"), default);
        var link = Assert.Single(entries, entry => entry.Kind == FileKind.Link);
        Assert.Equal(("link", true), (link.Name, link.IsNavigable));
        Assert.Equal(100, entries.Count(entry => entry.Kind == FileKind.Directory));
        Assert.Equal("key", Assert.Single(await server.ListAsync(At("site/link"), default)).Name);

        var result = await CompleteAsync(Overwriting, new(server, At("site"), Local, Here.Path));
        Assert.Equal(["link"], result.Notes.SkippedLinks);
        Assert.False(Path.Exists(Here["site/link"]));
    }

    [LiveFact]
    public async Task The_server_says_what_is_a_link()
    {
        var server = await OpenAsync();
        var client = ((SftpConnection)server.Connection).Client!;
        Remote.Write("folder/file", "");
        Directory.CreateSymbolicLink(Remote["link"], Path.GetFullPath(Remote["folder"]));

        // The answer for what is no link differs. On Windows it must also differ from the one for a junction.
        var noLink = OperatingSystem.IsWindows() ? StatusCode.Failure : StatusCode.BadMessage;
        foreach (var (name, expected) in new[]
        {
            ("link", StatusCode.Ok), ("folder", noLink), ("folder/file", noLink), ("missing", StatusCode.NoSuchFile),
        })
        {
            Assert.Equal(expected, await SshNetInternals.ReadLinkAsync(client, At(name), default).WaitAsync(TimeSpan.FromSeconds(10)));
        }
    }

    private async Task LinkFolderAsync(string link, string to, bool junction)
    {
        if (!junction)
        {
            Directory.CreateSymbolicLink(Remote[link], Path.GetFullPath(Remote[to]));
            return;
        }

        await StartAsync("cmd", ["/c", "mklink", "/J", Path.GetFullPath(Remote[link]), Path.GetFullPath(Remote[to])]);
    }

    private static async Task StartAsync(string program, string[] arguments)
    {
        using var process = Process.Start(new ProcessStartInfo(program, arguments) { RedirectStandardOutput = true })!;
        await process.StandardOutput.ReadToEndAsync();
        await process.WaitForExitAsync();
        Assert.Equal(0, process.ExitCode);
    }

    private async Task<TransferProgress> RunAsync(TransferRequest request) =>
        (await Overwriting.WaitAsync(Overwriting.Enqueue(request)).WaitAsync(TimeSpan.FromSeconds(60)))!;
}
