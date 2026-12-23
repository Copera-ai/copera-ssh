namespace CoperaSSH.Sftp.Tests;

public class BrowserModelTests
{
    private readonly MemoryServer _server = new MemoryServer()
        .Folder("/home").Folder("/home/sub").Folder("/home/sub/deep").File("/home/file10.txt", "0123456789").File("/home/file2.txt", "ab")
        .File("/home/.secret").Link("/home/zlink", "/home/sub").File("/home/Álbum.zip", "abc");

    [Fact]
    public void Folders_come_first_and_numbers_sort_as_numbers() => UiThread.Run(async () =>
    {
        var model = await LoadedAsync();
        Assert.Equal(["sub", "zlink", "Álbum.zip", "file2.txt", "file10.txt"], Names(model));

        model.Sort = new BrowserSort(BrowserSortKey.Size, Ascending: false);
        Assert.Equal(["file10.txt", "Álbum.zip", "file2.txt"], Names(model).Skip(2));

        model.FilterText = " album ";
        Assert.Equal(["Álbum.zip"], Names(model));

        model.FilterText = "";
        model.ToggleHiddenFiles();
        Assert.Contains(".secret", Names(model));
    });

    [Fact]
    public void Navigation_has_a_history() => UiThread.Run(async () =>
    {
        var model = await LoadedAsync();
        Assert.True(await model.OpenAsync(model.VisibleEntries[0]));
        Assert.True(await model.NavigateAsync("/home/sub/deep"));

        await model.GoBackAsync();
        Assert.Equal(("/home/sub", true, true), (model.Path, model.CanGoBack, model.CanGoForward));
        await model.GoForwardAsync();
        Assert.Equal("/home/sub/deep", model.Path);
        await model.GoUpAsync();
        Assert.Equal(("/home/sub", false), (model.Path, model.CanGoForward));
        Assert.Equal(["/", "home", "sub"], model.Breadcrumbs.Select(crumb => crumb.Name));
    });

    [Fact]
    public void A_failed_navigation_stays_and_keeps_the_typed_path() => UiThread.Run(async () =>
    {
        var model = await LoadedAsync();
        model.BeginEditingPath();
        model.EditablePath = "/nowhere";

        Assert.False(await model.CommitEditedPathAsync());

        Assert.Equal(("/home", true, "/nowhere"), (model.Path, model.IsEditingPath, model.EditablePath));
        Assert.Equal(FileError.NotFound, model.LastError!.Error);
        Assert.False(model.CanGoBack);
        Assert.False(model.IsLoading);
        await model.RefreshAsync();
        Assert.Null(model.LastError);
    });

    [Fact]
    public void The_newest_navigation_wins() => UiThread.Run(async () =>
    {
        var model = await LoadedAsync();
        var slow = new TaskCompletionSource();
        _server.BeforeList = path => path == "/home/sub" ? slow.Task : Task.CompletedTask;

        var first = model.NavigateAsync("/home/sub");
        await model.NavigateAsync("/home/sub/deep");
        slow.SetResult();

        Assert.False(await first);
        Assert.Equal("/home/sub/deep", model.Path);
    });

    [Fact]
    public void Changes_refresh_and_select() => UiThread.Run(async () =>
    {
        var model = await LoadedAsync();
        await model.CreateFolderAsync(" new ");
        Assert.Equal("/home/new", Assert.Single(model.Selection));

        await model.RenameAsync(model.Entries.Single(entry => entry.Name == "file2.txt"), "renamed.txt");
        Assert.Equal("renamed.txt", Assert.Single(model.SelectedEntries).Name);

        await model.RenameAsync(model.SelectedEntries[0], "a/b");
        Assert.Equal(FileError.InvalidName, model.LastError!.Error);
        await model.CreateFolderAsync("new");
        Assert.Equal(FileError.AlreadyExists, model.LastError!.Error);

        await model.SetPermissionsAsync(model.SelectedEntries[0], new PermissionMode(0b110_000_000));
        Assert.Equal("-rw-------", model.SelectedEntries[0].PermissionsText);
    });

    [Fact]
    public void Deleting_goes_on_after_a_failure_and_reports_it() => UiThread.Run(async () =>
    {
        var model = await LoadedAsync();
        Assert.Null(model.RequestDelete());
        _server.Broken.Add("/home/file2.txt");
        model.Selection = new HashSet<string> { "/home/file2.txt", "/home/file10.txt", "/home/sub" };

        var confirmation = model.RequestDelete()!;
        Assert.Contains("3 items", confirmation.Title, StringComparison.Ordinal);
        Assert.Contains("Folders", confirmation.Message, StringComparison.Ordinal);
        await model.DeleteAsync(confirmation);

        Assert.Equal(FileError.AccessDenied, model.LastError!.Error);
        Assert.Equal(["file2.txt", "zlink", "Álbum.zip"], Names(model).Order(StringComparer.Ordinal));
        Assert.Equal("/home/file2.txt", Assert.Single(model.Selection));
    });

    private async Task<BrowserModel> LoadedAsync()
    {
        var model = new BrowserModel(_server);
        await model.LoadAsync();
        return model;
    }

    private static IEnumerable<string> Names(BrowserModel model) => model.VisibleEntries.Select(entry => entry.Name);
}
