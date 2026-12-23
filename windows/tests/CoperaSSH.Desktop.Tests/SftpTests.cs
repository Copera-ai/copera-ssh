using CoperaSSH.Core;
using CoperaSSH.Sftp;
using CoperaSSH.Ssh;

namespace CoperaSSH.Desktop.Tests;

public sealed class SftpTests
{
    /// <summary>This PC with a file and a folder at the left, and the host "nas" at the right.</summary>
    private static void Run(Func<Bench, SftpModel, Task> test) => Bench.Run(
        async bench =>
        {
            File.WriteAllText(Path.Combine(bench.LocalFolder, "notes.txt"), "from this PC");
            Directory.CreateDirectory(Path.Combine(bench.LocalFolder, "photos"));
            File.WriteAllText(Path.Combine(bench.ServerFolder, "server.log"), "from the server");
            var sftp = bench.Main.Sftp;
            var opening = sftp.OpenHostAsync(bench.HostNamed("nas").Id);
            await UiThread.Until(() => bench.Transport.Sessions.Count == 1);
            await opening;
            bench.Transport.Last.Go(new SessionStage.Ready());
            await UiThread.Until(() => sftp.Right.Browser is { Path.Length: > 0 } && sftp.Left.Browser is { Path.Length: > 0 });
            await test(bench, sftp);
        },
        demo: true);

    private static void Select(SftpPane pane, params string[] names) =>
        pane.Browser!.Selection = pane.Browser.Entries.Where(entry => names.Contains(entry.Name)).Select(entry => entry.Path).ToHashSet();

    /// <summary>One at a time: two copies run at once, and either could ask first. The gate keeps the first ones running.</summary>
    private static async Task CopyAndAskAsync(Bench bench, SftpModel sftp, string name, ConflictDecision answer, bool asks = true)
    {
        var asked = bench.Dialogs.Conflicts.Count;
        bench.Dialogs.Conflict = answer;
        sftp.Copy(sftp.Left, [sftp.Left.Browser!.Entries.Single(entry => entry.Name == name).Path], sftp.Right, folder: null);
        if (asks)
        {
            await UiThread.Until(() => bench.Dialogs.Conflicts.Count == asked + 1);
        }
    }

    private static IEnumerable<string> Names(SftpPane pane) => pane.Browser!.VisibleEntries.Select(entry => entry.Name);

    [Fact]
    public void Connect_with_SFTP_shows_the_tab_with_this_PC_and_the_host() => Run((bench, sftp) =>
    {
        Assert.Equal(TabSelection.Sftp, bench.Main.Tabs.Selection);
        Assert.True(sftp.Left.IsLocal);
        Assert.Equal(["photos", "notes.txt"], Names(sftp.Left));
        Assert.Equal("nas", sftp.Right.Title);
        Assert.Equal(["server.log"], Names(sftp.Right));
        Assert.Null(sftp.Right.Connection);
        return Task.CompletedTask;
    });

    [Fact]
    public void A_host_goes_to_the_left_when_this_PC_is_at_the_right() => Run(async (bench, sftp) =>
    {
        sftp.Left.Close();
        await sftp.Right.OpenLocalAsync();
        await sftp.OpenHostAsync(bench.HostNamed("nas").Id);
        Assert.NotNull(sftp.Left.Connection);
        Assert.True(sftp.Right.IsLocal);
    });

    [Fact]
    public void A_copy_shows_up_in_the_other_pane_and_in_the_list() => Run(async (_, sftp) =>
    {
        Select(sftp.Left, "notes.txt");
        await sftp.RunAsync(sftp.Left, BrowserAction.CopyToTarget);
        await UiThread.Until(() => Names(sftp.Right).Contains("notes.txt") && sftp.Transfers.HasFinished);
        var row = Assert.Single(sftp.Transfers.Rows);
        Assert.Equal(("notes.txt", "Done · 12 bytes", 100.0), (row.Name, row.Status, row.Percent));
        Assert.Equal("All done", sftp.Transfers.Summary);
        sftp.Transfers.ClearFinished();
        Assert.Empty(sftp.Transfers.Rows);
    });

    [Fact]
    public void Opening_a_file_of_the_server_downloads_it_and_one_of_this_PC_starts_its_app() => Run(async (bench, sftp) =>
    {
        await sftp.OpenAsync(sftp.Right, sftp.Right.Browser!.Entries[0]);
        await UiThread.Until(() => Names(sftp.Left).Contains("server.log"));
        Assert.Null(bench.Shell.Opened);

        await sftp.OpenAsync(sftp.Left, sftp.Left.Browser!.Entries.Single(entry => entry.Name == "notes.txt"));
        Assert.Equal(Path.Combine(bench.LocalFolder, "notes.txt"), bench.Shell.Opened);

        sftp.Left.Close();
        await sftp.OpenAsync(sftp.Right, sftp.Right.Browser!.Entries[0]);
        Assert.Contains("server.log", sftp.Right.Message, StringComparison.Ordinal);
        sftp.Right.DismissMessage();
        Assert.Null(sftp.Right.Message);
    });

    [Fact]
    public void An_answer_for_all_counts_until_the_queue_is_empty() => Run(async (bench, sftp) =>
    {
        foreach (var name in new[] { "a.txt", "b.txt" })
        {
            File.WriteAllText(Path.Combine(bench.LocalFolder, name), "new");
            File.WriteAllText(Path.Combine(bench.ServerFolder, name), "old");
        }

        await sftp.Left.Browser!.RefreshAsync();
        bench.LocalFiles.Gate = new TaskCompletionSource();
        bench.Dialogs.Conflict = new ConflictDecision(ConflictResolution.Overwrite, ApplyToAll: true);
        Select(sftp.Left, "a.txt", "b.txt");
        await sftp.RunAsync(sftp.Left, BrowserAction.CopyToTarget);
        await UiThread.Until(() => bench.Dialogs.Conflicts.Count == 1);
        bench.LocalFiles.Gate.SetResult();
        await UiThread.Until(() => sftp.Transfers.Rows.Count(row => row.IsFinished) == 2);
        Assert.Equal("new", File.ReadAllText(Path.Combine(bench.ServerFolder, "b.txt")));
        var question = Assert.Single(bench.Dialogs.Conflicts);
        Assert.Equal("From this PC", question.SourceLabel);
        Assert.Contains("already on the server", question.Message, StringComparison.Ordinal);

        bench.Dialogs.Conflict = new ConflictDecision(ConflictResolution.Skip);
        await UiThread.Until(() => sftp.Transfers.ActiveCount == 0);
        await Task.Delay(20);
        await sftp.RunAsync(sftp.Left, BrowserAction.CopyToTarget);
        await UiThread.Until(() => sftp.Transfers.Rows.Count(row => row.Progress.State == TransferState.Skipped) == 2);
        Assert.Equal(3, bench.Dialogs.Conflicts.Count);
    });

    [Fact]
    public void Overwrite_for_all_never_deletes_a_folder_that_has_the_name_of_a_file() => Run(async (bench, sftp) =>
    {
        File.WriteAllText(Path.Combine(bench.LocalFolder, "a.txt"), "new");
        File.WriteAllText(Path.Combine(bench.LocalFolder, "b"), "new");
        File.WriteAllText(Path.Combine(bench.ServerFolder, "a.txt"), "old");
        var kept = Path.Combine(Directory.CreateDirectory(Path.Combine(bench.ServerFolder, "b")).FullName, "kept.txt");
        File.WriteAllText(kept, "kept");
        await sftp.Left.Browser!.RefreshAsync();
        var gate = bench.LocalFiles.Gate = new TaskCompletionSource();
        await CopyAndAskAsync(bench, sftp, "a.txt", new ConflictDecision(ConflictResolution.Overwrite, ApplyToAll: true));
        await CopyAndAskAsync(bench, sftp, "b", new ConflictDecision(ConflictResolution.Skip));
        gate.SetResult();
        await UiThread.Until(() => sftp.Transfers.Rows.Count(row => row.IsFinished) == 2);

        Assert.Equal("kept", File.ReadAllText(kept));
        Assert.Equal("new", File.ReadAllText(Path.Combine(bench.ServerFolder, "a.txt")));
        Assert.True(bench.Dialogs.Conflicts[0].CanApplyToAll);
        Assert.Null(bench.Dialogs.Conflicts[0].Warning);
        var question = bench.Dialogs.Conflicts[1];
        Assert.False(question.CanApplyToAll);
        Assert.Equal(ConflictResolution.Skip, question.Suggested);
        Assert.Equal("Overwrite deletes the folder “b” and everything in it.", question.Warning);
    });

    [Fact]
    public void An_answer_about_a_folder_in_the_way_is_not_kept_for_the_files_after_it() => Run(async (bench, sftp) =>
    {
        File.WriteAllText(Path.Combine(bench.LocalFolder, "a"), "new");
        File.WriteAllText(Path.Combine(bench.LocalFolder, "b.txt"), "new");
        Directory.CreateDirectory(Path.Combine(bench.ServerFolder, "a"));
        File.WriteAllText(Path.Combine(bench.ServerFolder, "b.txt"), "old");
        await sftp.Left.Browser!.RefreshAsync();
        var gate = bench.LocalFiles.Gate = new TaskCompletionSource();
        await CopyAndAskAsync(bench, sftp, "a", new ConflictDecision(ConflictResolution.Overwrite, ApplyToAll: true));
        await CopyAndAskAsync(bench, sftp, "b.txt", new ConflictDecision(ConflictResolution.Skip));
        gate.SetResult();
        await UiThread.Until(() => sftp.Transfers.Rows.Count(row => row.IsFinished) == 2);
        Assert.Equal("old", File.ReadAllText(Path.Combine(bench.ServerFolder, "b.txt")));
    });

    [Fact]
    public void Overwrite_for_all_asks_again_when_stopping_would_lose_the_old_file() => Run(async (bench, sftp) =>
    {
        foreach (var name in new[] { "a.txt", "b.txt", "c.txt" })
        {
            File.WriteAllText(Path.Combine(bench.LocalFolder, name), "new");
            File.WriteAllText(Path.Combine(bench.ServerFolder, name), "old");
        }

        bench.ServerFiles.Unsafe.UnionWith(["b.txt", "c.txt"]);
        await sftp.Left.Browser!.RefreshAsync();
        var gate = bench.LocalFiles.Gate = new TaskCompletionSource();
        await CopyAndAskAsync(bench, sftp, "a.txt", new ConflictDecision(ConflictResolution.Overwrite, ApplyToAll: true));
        await CopyAndAskAsync(bench, sftp, "b.txt", new ConflictDecision(ConflictResolution.Overwrite, ApplyToAll: true));
        await CopyAndAskAsync(bench, sftp, "c.txt", new ConflictDecision(ConflictResolution.Skip), asks: false);
        gate.SetResult();
        await UiThread.Until(() => sftp.Transfers.Rows.Count(row => row.IsFinished) == 3);
        Assert.Equal(2, bench.Dialogs.Conflicts.Count); // The second answer was given with the warning, so it covers the third.
        Assert.Null(bench.Dialogs.Conflicts[0].Warning);
        Assert.Contains("the old one is lost", bench.Dialogs.Conflicts[1].Warning, StringComparison.Ordinal);
    });

    [Fact]
    public void Merge_for_all_asks_again_when_folders_may_be_links() => Run(async (bench, sftp) =>
    {
        foreach (var name in new[] { "a", "b", "c" })
        {
            File.WriteAllText(Path.Combine(Directory.CreateDirectory(Path.Combine(bench.LocalFolder, name)).FullName, "x"), "new");
            Directory.CreateDirectory(Path.Combine(bench.ServerFolder, name));
        }

        await sftp.Left.Browser!.RefreshAsync();
        var gate = bench.LocalFiles.Gate = new TaskCompletionSource();
        await CopyAndAskAsync(bench, sftp, "a", new ConflictDecision(ConflictResolution.Overwrite, ApplyToAll: true));
        bench.ServerFiles.MayHideLinks = true;
        await CopyAndAskAsync(bench, sftp, "b", new ConflictDecision(ConflictResolution.Overwrite, ApplyToAll: true));
        await CopyAndAskAsync(bench, sftp, "c", new ConflictDecision(ConflictResolution.Skip), asks: false);
        gate.SetResult();
        await UiThread.Until(() => sftp.Transfers.Rows.Count(row => row.IsFinished) == 3);

        Assert.Equal(2, bench.Dialogs.Conflicts.Count);
        Assert.Null(bench.Dialogs.Conflicts[0].Warning);
        Assert.Equal(
            "Folders on this server may be links to other places. Files are written where they lead.", bench.Dialogs.Conflicts[1].Warning);
        Assert.True(File.Exists(Path.Combine(bench.ServerFolder, "c", "x")));
    });

    [Fact]
    public void A_cancelled_copy_refreshes_the_pane_too() => Run(async (bench, sftp) =>
    {
        bench.LocalFiles.Gate = new TaskCompletionSource();
        Select(sftp.Left, "notes.txt");
        await sftp.RunAsync(sftp.Left, BrowserAction.CopyToTarget);
        await UiThread.Until(() => sftp.Transfers.ActiveCount == 1);
        File.Delete(Path.Combine(bench.ServerFolder, "server.log")); // Stands for what the copy removed.
        sftp.Transfers.Cancel(sftp.Transfers.Rows[0]);
        await UiThread.Until(() => !Names(sftp.Right).Any());
    });

    [Fact]
    public void Closing_a_pane_stops_its_copies_before_the_connection() => Run(async (bench, sftp) =>
    {
        bench.LocalFiles.Gate = new TaskCompletionSource();
        Select(sftp.Left, "notes.txt");
        await sftp.RunAsync(sftp.Left, BrowserAction.CopyToTarget);
        await UiThread.Until(() => sftp.Transfers.ActiveCount == 1);
        sftp.Right.Close();
        Assert.True(sftp.Right.IsEmpty);
        await UiThread.Until(() => bench.Transport.Last.IsDisconnected);
        await UiThread.Until(() => sftp.Transfers.ActiveCount == 0);
        Assert.Equal(TransferState.Cancelled, sftp.Transfers.Rows[0].Progress.State);
        Assert.DoesNotContain("All done", sftp.Transfers.Summary, StringComparison.Ordinal);
        Assert.False(File.Exists(Path.Combine(bench.ServerFolder, "notes.txt")));
    });

    [Fact]
    public void A_lost_connection_keeps_the_list_and_reconnects_to_the_same_folder() => Run(async (bench, sftp) =>
    {
        var folder = Directory.CreateDirectory(Path.Combine(bench.ServerFolder, "logs")).FullName;
        await sftp.Right.Browser!.NavigateAsync(folder);
        sftp.Right.Browser.ToggleHiddenFiles();
        sftp.Right.Browser.Sort = new BrowserSort(BrowserSortKey.Size, Ascending: false);
        bench.Transport.Last.Fail(new SshFailure.KeepaliveTimeout());
        await UiThread.Until(() => sftp.Right.IsConnectionLost);
        Assert.NotNull(sftp.Right.Browser);
        Assert.NotNull(sftp.Right.Message);

        await sftp.Right.ReconnectAsync();
        await UiThread.Until(() => bench.Transport.Sessions.Count == 2);
        Assert.NotNull(sftp.Right.Connection);
        bench.Transport.Last.Go(new SessionStage.Ready());
        await UiThread.Until(() => sftp.Right.Browser is { Path.Length: > 0 });
        Assert.Equal(folder, sftp.Right.Browser!.Path);
        Assert.True(sftp.Right.Browser.ShowHidden);
        Assert.Equal(BrowserSortKey.Size, sftp.Right.Browser.Sort.Key);
        Assert.False(sftp.Right.IsConnectionLost);
    });

    [Fact]
    public void A_listing_that_finds_the_connection_gone_offers_to_reconnect() => Run(async (bench, sftp) =>
    {
        bench.ServerFiles.IsGone = true;
        await sftp.RunAsync(sftp.Right, BrowserAction.Refresh);
        Assert.True(sftp.Right.IsConnectionLost);
        Assert.Equal("The connection is gone", sftp.Right.Message);
    });

    [Fact]
    public void Names_are_edited_in_place_and_ending_twice_does_nothing() => Run(async (_, sftp) =>
    {
        Select(sftp.Left, "notes.txt");
        await sftp.RunAsync(sftp.Left, BrowserAction.Rename);
        Assert.NotNull(sftp.Left.Renaming);
        await sftp.Left.CommitRenameAsync("diary.txt");
        await sftp.Left.CommitRenameAsync("other.txt");
        Assert.Equal(["photos", "diary.txt"], Names(sftp.Left));
        Assert.Null(sftp.Left.Renaming);
    });

    [Fact]
    public void Deleting_asks_first() => Run(async (bench, sftp) =>
    {
        bench.Dialogs.Answer = DialogChoice.Cancel;
        Select(sftp.Left, "notes.txt", "photos");
        await sftp.RunAsync(sftp.Left, BrowserAction.Delete);
        Assert.Equal(2, sftp.Left.Browser!.Entries.Count);
        var request = Assert.Single(bench.Dialogs.Asked);
        Assert.True(request.IsDestructive);
        Assert.Equal("Delete 2 items on this PC?", request.Title);
        Assert.Contains("photos", request.Message, StringComparison.Ordinal);

        Select(sftp.Right, "server.log");
        await sftp.RunAsync(sftp.Right, BrowserAction.Delete);
        Assert.Equal("Delete “server.log” on nas?", bench.Dialogs.Asked[^1].Title);

        bench.Dialogs.Answer = DialogChoice.Primary;
        await sftp.RunAsync(sftp.Left, BrowserAction.Delete);
        Assert.Empty(sftp.Left.Browser.Entries);
    });

    [Fact]
    public void Folders_and_permissions_go_through_their_dialogs() => Run(async (bench, sftp) =>
    {
        bench.Dialogs.Text = "reports";
        await sftp.RunAsync(sftp.Right, BrowserAction.NewFolder);
        Assert.Contains("reports", Names(sftp.Right));
        Select(sftp.Left, "notes.txt");
        Assert.False(sftp.IsEnabled(sftp.Left, BrowserAction.EditPermissions));
        if (!OperatingSystem.IsWindows())
        {
            bench.Dialogs.Permissions = PermissionMode.ParseOctal("600");
            Select(sftp.Right, "server.log");
            await sftp.RunAsync(sftp.Right, BrowserAction.EditPermissions);
            Assert.Equal("600", sftp.Right.Browser!.Entries.Single(entry => entry.Name == "server.log").Permissions?.Octal);
        }
    });

    [Fact]
    public void Copying_needs_a_folder_at_the_other_side_and_a_drop_another_place() => Run(async (_, sftp) =>
    {
        Select(sftp.Left, "notes.txt");
        Assert.True(sftp.IsEnabled(sftp.Left, BrowserAction.CopyToTarget));
        Assert.False(SftpModel.CanDrop(sftp.Left, sftp.Left, folder: null));
        var photos = sftp.Left.Browser!.Entries.Single(entry => entry.Name == "photos").Path;
        sftp.Copy(sftp.Left, [.. sftp.Left.Browser.Selection], sftp.Left, photos);
        await UiThread.Until(() => File.Exists(Path.Combine(photos, "notes.txt")));

        sftp.Right.Close();
        Assert.False(sftp.IsEnabled(sftp.Left, BrowserAction.CopyToTarget));
        Assert.False(sftp.IsEnabled(sftp.Right, BrowserAction.Close));
    });

    [Fact]
    public void A_pane_asks_for_a_missing_user_name_and_saves_a_password_that_worked() => Bench.Run(
        async bench =>
        {
            var host = await bench.AddAsync(new Host { VaultId = bench.Vault, Address = "files.example.com" });
            var sftp = bench.Main.Sftp;
            await sftp.OpenHostAsync(host.Id);
            var connection = sftp.Right.Connection!;
            await UiThread.Until(() => connection.NeedsUsername);
            Assert.Null(connection.Failure);
            await connection.ProvideUsernameAsync("ana", save: true);
            await UiThread.Until(() => bench.Transport.Sessions.Count == 1);
            var password = bench.Transport.Last.Request.Prompts.RespondAsync(new AuthPrompt.Password("ana", "files.example.com"), CancellationToken.None);
            await UiThread.Until(() => connection.Prompts.Pending is not null);
            connection.Answer("fictitious", savePassword: true);
            Assert.Equal("fictitious", await password);
            bench.Transport.Last.Go(new SessionStage.Ready());
            await UiThread.Until(() => bench.Snapshot.Find<Host>(host.Id) is { Password: "fictitious", Username: "ana" });
            Assert.NotNull(sftp.Right.Browser);
        });

    [Fact]
    public void A_failure_can_be_started_over_and_leaving_empties_the_pane() => Bench.Run(
        async bench =>
        {
            var sftp = bench.Main.Sftp;
            await sftp.PickAsync(sftp.Right, bench.HostNamed("nas").Id);
            var connection = sftp.Right.Connection!;
            bench.Transport.Last.Fail(new SshFailure.KeepaliveTimeout());
            await UiThread.Until(() => connection.Failure is not null);
            Assert.True(connection.Track.IsFailed);
            await connection.StartAsync();
            Assert.Null(connection.Failure);
            Assert.Equal(2, bench.Transport.Sessions.Count);
            connection.Leave();
            Assert.True(sftp.Right.IsEmpty);
            await UiThread.Until(() => bench.Transport.Last.IsDisconnected);
        },
        demo: true);

    [Fact]
    public void The_picker_finds_hosts_by_name() => Bench.Run(
        bench =>
        {
            Assert.Equal(bench.Snapshot.Hosts.Count(), bench.Main.Sftp.FindHosts("").Count);
            Assert.Equal("nas", Assert.Single(bench.Main.Sftp.FindHosts("nas")).Title);
            return Task.CompletedTask;
        },
        demo: true);
}
