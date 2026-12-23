using CoperaSSH.Sync;
using CoperaSSH.Sync.Tests;
using Microsoft.Data.Sqlite;

namespace CoperaSSH.Desktop.Tests;

/// <summary>A copy of the account's vaults that this version of the app cannot read, with changes that never synced.</summary>
public sealed class CacheProblemTests
{
    [Fact]
    public void AnOlderCopyWithUnsentChangesStaysUntilTheUserSaysYes() => Run(async (app, file) =>
    {
        var before = File.ReadAllBytes(file);
        Assert.Equal(AccountScreen.CacheProblem, app.Screen);
        Assert.Equal((SyncError.CacheOutdated, 2), (app.Account.CacheProblem!.Error, app.Account.CacheProblem.Count));
        Assert.Null(app.Account.Error);

        await app.Account.RetryCacheAsync();
        app.Dialogs.Answer = DialogChoice.Cancel;
        await app.Account.DeleteCacheAsync();
        Assert.Equal("2 changes have not synced. Delete them?", app.Dialogs.Asked.Single().Title);
        Assert.Equal(AccountScreen.CacheProblem, app.Screen);
        Assert.Equal(before, File.ReadAllBytes(file));

        app.Dialogs.Answer = DialogChoice.Primary;
        await app.Account.DeleteCacheAsync();
        Assert.Equal(AccountScreen.SignIn, app.Screen);
        Assert.Null(app.Account.Error);
        Assert.False(File.Exists(file));
        await app.Account.SignInAsync();
        Assert.Equal(AccountScreen.Pairing, app.Screen);
    });

    [Fact]
    public void ThePersonCanGoOnWithoutTheAccountAndFindsTheCopyAgain() => Run(async (app, file) =>
    {
        app.Account.LeaveSignIn();
        Assert.Equal(AccountScreen.Welcome, app.Screen);
        await app.Account.UseLocalOnlyAsync();
        Assert.Equal(AccountScreen.None, app.Screen);
        await app.Account.SignInAsync();
        Assert.Equal(AccountScreen.CacheProblem, app.Screen);
        Assert.True(File.Exists(file));
        app.Account.LeaveSignIn();
        Assert.Equal(AccountScreen.None, app.Screen);
    });

    private static void Run(Func<AccountBench, string, Task> test) => UiThread.Run(async () =>
    {
        using var folder = new TemporaryFolder();
        await using var app = new AccountBench(new FakeServer(), folder: folder.Path);
        await app.Main.StartAsync();
        await app.SetUpAsync();
        await app.Main.DisposeAsync();
        var file = Directory.GetFiles(Path.Combine(folder.Path, "account"), "*.sqlite").Single();
        File.Delete(file);
        using (var connection = new SqliteConnection($"Data Source={file};Pooling=False"))
        {
            connection.Open();
            using var command = connection.CreateCommand();
            command.CommandText = "CREATE TABLE outbox (blob BLOB); INSERT INTO outbox VALUES (x'01'), (x'02'); PRAGMA user_version = 1;";
            command.ExecuteNonQuery();
        }

        await app.RelaunchAsync();
        await test(app, file);
    });
}
