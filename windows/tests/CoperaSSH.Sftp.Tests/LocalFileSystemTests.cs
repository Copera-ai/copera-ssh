namespace CoperaSSH.Sftp.Tests;

public sealed class LocalFileSystemTests : IDisposable
{
    private readonly TempFolder _folder = new();
    private readonly LocalFileSystem _files;

    public LocalFileSystemTests() => _files = new LocalFileSystem(_folder.Path, windowsNames: true);

    public void Dispose() => _folder.Dispose();

    [Theory]
    [InlineData("..")]
    [InlineData("a/b")]
    [InlineData("..\\evil")]
    [InlineData("C:evil")]
    [InlineData("nul")]
    [InlineData("x.")]
    public void No_name_leads_out_of_the_folder(string name) =>
        Assert.Equal(FileError.InvalidName, Assert.Throws<FileException>(() => _files.Join(_folder.Path, name)).Error);

    [Fact]
    public async Task Typed_paths_are_understood()
    {
        var inside = _folder["sub"];

        Assert.Equal(_folder.Path, await _files.CanonicalizeAsync(" ~ ", default));
        Assert.Equal(inside, await _files.CanonicalizeAsync("~/sub", default));
        Assert.Equal(inside, await _files.CanonicalizeAsync($"\"{inside}\"", default));
        Assert.Equal(inside, await _files.CanonicalizeAsync(_folder["x/../sub"], default));
    }

    [Fact]
    public async Task Listing_describes_files_folders_and_links()
    {
        _folder.Write("a.txt", "hello");
        _folder.Write(".hidden", "");
        Directory.CreateDirectory(_folder["sub"]);
        MakeLink("link", _folder["sub"]);
        MakeLink("dangling", _folder["nowhere"]);

        var entries = (await _files.ListAsync(_folder.Path, default)).ToDictionary(entry => entry.Name);

        Assert.Equal((FileKind.File, 5L), (entries["a.txt"].Kind, entries["a.txt"].Size));
        Assert.True(entries[".hidden"].IsHidden);
        Assert.Equal(FileKind.Directory, entries["sub"].Kind);
        Assert.Equal((FileKind.Link, true, _folder["sub"]), (entries["link"].Kind, entries["link"].IsNavigable, entries["link"].LinkTarget));
        Assert.Equal((FileKind.Link, false), (entries["dangling"].Kind, entries["dangling"].IsNavigable));
        Assert.Equal(FileKind.Directory, (await _files.FindAsync(_folder["link"], followLink: true, default))!.Kind);
        Assert.Null(await _files.FindAsync(_folder["missing"], followLink: false, default));
    }

    [Fact]
    public async Task Deleting_a_link_keeps_what_it_leads_to()
    {
        _folder.Write("target/keep.txt", "x");
        Directory.CreateDirectory(_folder["doomed"]);
        MakeLink("link", _folder["target"]);
        MakeLink("doomed/inner", _folder["target"]);

        await DeleteAsync("link");
        await DeleteAsync("doomed");

        Assert.Equal(["target", "target/keep.txt"], _folder.Everything());
    }

    [Fact]
    public async Task Deleting_a_folder_with_a_junction_keeps_what_it_leads_to()
    {
        if (!OperatingSystem.IsWindows())
        {
            return; // no junctions
        }

        using var folder = new TempFolder();
        folder.Write("outside/precious", "years of work");
        folder.Write("work/z", "1");
        using (var process = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(
            "cmd", ["/c", "mklink", "/J", folder["work\\link"], folder["outside"]])
        { RedirectStandardOutput = true })!)
        {
            await process.WaitForExitAsync();
            Assert.Equal(0, process.ExitCode);
        }

        var side = new LocalFileSystem(folder.Path, windowsNames: true);
        await side.DeleteAsync((await side.FindAsync(folder["work"], followLink: false, default))!, default);

        Assert.Equal(["outside", "outside/precious"], folder.Everything());
    }

    [Fact]
    public async Task Renaming_refuses_a_taken_name_and_can_change_only_case()
    {
        _folder.Write("a.txt", "a");
        _folder.Write("b.txt", "b");
        _folder.Write("folder/x", "x");

        var taken = await Assert.ThrowsAsync<FileException>(() => RenameAsync("a.txt", "b.txt"));
        await RenameAsync("a.txt", "A.txt");
        await RenameAsync("folder", "Folder");

        Assert.Equal(FileError.AlreadyExists, taken.Error);
        Assert.Equal(["A.txt", "Folder", "Folder/x", "b.txt"], _folder.Everything());
        Assert.Equal("b", _folder.Read("b.txt"));
    }

    [Fact]
    public async Task Writing_replaces_a_link_instead_of_its_target()
    {
        var target = _folder.Write("target.txt", "old");
        MakeLink("link.txt", target, directory: false);

        await _files.WriteAsync(_folder["link.txt"], new MemoryStream("new"u8.ToArray()), null, default);

        Assert.Equal(("old", "new"), (_folder.Read("target.txt"), _folder.Read("link.txt")));
        Assert.Null(new FileInfo(_folder["link.txt"]).LinkTarget);
    }

    [Fact]
    public async Task Failures_say_what_is_wrong()
    {
        _folder.Write("a.txt", "");

        await FailsAsync(FileError.NotFound, () => _files.ListAsync(_folder["missing"], default));
        await FailsAsync(FileError.NotFound, () => _files.ReadAsync(_folder["missing"], Stream.Null, default));
        await FailsAsync(FileError.AlreadyExists, () => _files.CreateDirectoryAsync(_folder["a.txt"], default));
    }

    [Fact]
    public async Task Paths_longer_than_260_characters_work()
    {
        var path = _folder.Path;
        for (var level = 0; level < 6; level++)
        {
            path = _files.Join(path, new string((char)('a' + level), 60));
            await _files.CreateDirectoryAsync(path, default);
        }

        var file = _files.Join(path, "file.txt");
        await _files.WriteAsync(file, new MemoryStream("long"u8.ToArray()), null, default);

        Assert.True(file.Length > 360);
        Assert.Equal(4, Assert.Single(await _files.ListAsync(path, default)).Size);
        Assert.Equal(file, await _files.CanonicalizeAsync(file, default));
        await DeleteAsync(new string('a', 60));
        Assert.Empty(_folder.Everything());
    }

    [Fact]
    public void Breadcrumbs_start_at_the_root()
    {
        var crumbs = _files.GetBreadcrumbs(_folder.Path);

        Assert.Equal(Path.GetPathRoot(_folder.Path), crumbs[0].Path);
        Assert.Equal(_folder.Path, crumbs[^1].Path);
        Assert.Equal(crumbs[0].Path, _files.GetParent(crumbs[0].Path));
    }

    private static async Task FailsAsync(FileError error, Func<Task> action) =>
        Assert.Equal(error, (await Assert.ThrowsAsync<FileException>(action)).Error);

    private async Task DeleteAsync(string name) =>
        await _files.DeleteAsync((await _files.FindAsync(_folder[name], followLink: false, default))!, default);

    private async Task RenameAsync(string name, string newName) =>
        await _files.RenameAsync((await _files.FindAsync(_folder[name], followLink: false, default))!, newName, default);

    private void MakeLink(string name, string target, bool directory = true)
    {
        if (directory)
        {
            Directory.CreateSymbolicLink(_folder[name], target);
        }
        else
        {
            File.CreateSymbolicLink(_folder[name], target);
        }
    }
}
