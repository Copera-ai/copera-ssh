using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Updates;

namespace CoperaSSH.Desktop.Tests;

public sealed class UpdatesTests
{
    [Fact]
    public void The_stored_choice_reaches_the_updater_before_it_starts_and_a_change_is_kept()
    {
        var settings = new SettingsStore(null);
        settings.Update(current => current with { ChecksForUpdates = false });
        using var service = new FakeUpdates { AutomaticChecks = true };
        var updates = new UpdatesModel(service, settings);
        Assert.False(service.AutomaticChecks);

        updates.ChecksAutomatically = true;
        Assert.True(service.AutomaticChecks);
        Assert.True(settings.Current.ChecksForUpdates);
    }

    [Theory]
    [InlineData(UpdatePhase.Unavailable, false, false)]
    [InlineData(UpdatePhase.Idle, true, false)]
    [InlineData(UpdatePhase.Checking, false, false)]
    [InlineData(UpdatePhase.Downloading, false, false)]
    [InlineData(UpdatePhase.UpToDate, true, false)]
    [InlineData(UpdatePhase.ReadyToRestart, false, true)]
    public void Each_phase_offers_what_makes_sense(UpdatePhase phase, bool canCheck, bool canRestart)
    {
        using var service = new FakeUpdates { Status = new UpdateStatus { Phase = phase, Version = "1.2.3" } };
        var updates = new UpdatesModel(service, new SettingsStore(null));
        Assert.Equal((canCheck, canRestart), (updates.CanCheck, updates.CanRestart));
        Assert.NotEmpty(updates.Summary);
        Assert.Null(updates.Error);
    }

    [Fact]
    public void Every_failure_has_its_words()
    {
        foreach (var failure in Enum.GetValues<UpdateFailure>())
        {
            using var service = new FakeUpdates { Status = new UpdateStatus { Phase = UpdatePhase.Failed, Failure = failure, Version = "1.2.3" } };
            var isQuiet = failure is UpdateFailure.None or UpdateFailure.NotReadyToClose; // The user kept the app open.
            Assert.Equal(isQuiet, new UpdatesModel(service, new SettingsStore(null)).Error is null);
        }
    }

    [Fact]
    public void Without_an_updater_there_is_nothing_to_do()
    {
        var updates = new UpdatesModel(null, new SettingsStore(null));
        Assert.False(updates.IsAvailable);
        Assert.False(updates.CanCheck);
        Assert.True(updates.CheckAsync().IsCompletedSuccessfully);
    }

    [Fact]
    public void Restarting_asks_before_it_ends_even_one_connection() => Bench.Run(
        async bench =>
        {
            Assert.True(await bench.Main.PrepareToUpdateAsync());
            Assert.Empty(bench.Dialogs.Asked);

            bench.Main.Connect(bench.HostNamed("nas").Id);
            bench.Main.Tabs.SetState(bench.Main.Tabs.Tabs[0].Id, SessionState.Connected);
            bench.Dialogs.Answer = DialogChoice.Cancel;
            Assert.False(await bench.Main.PrepareToUpdateAsync());
            Assert.Equal("1 connection will close.", Assert.Single(bench.Dialogs.Asked).Message);

            bench.Dialogs.Answer = DialogChoice.Primary;
            Assert.True(await bench.Main.PrepareToUpdateAsync());
        },
        demo: true);

    [Fact]
    public void Nothing_is_installed_when_the_last_save_fails() => Bench.Run(
        async bench =>
        {
            var store = bench.Main.Store;
            store.SaveDelay = TimeSpan.FromMinutes(1);
            store.Update(bench.HostNamed("nas") with { ParentId = ItemId.NewId() }); // No such group: the vault refuses it.
            Assert.False(await bench.Main.PrepareToUpdateAsync());
            Assert.NotNull(store.LastError);
            Assert.True(await bench.Main.PrepareToUpdateAsync()); // An old error does not block the next try.
        },
        demo: true);

    [Fact]
    public void The_log_stays_small()
    {
        using var folder = new TemporaryFolder();
        var log = new UpdateLog(folder.Path);
        for (var line = 0; line < 5000; line++)
        {
            log.Write("update 1.2.3: a line of the usual length");
        }

        Assert.InRange(Directory.GetFiles(folder.Path).Sum(path => new FileInfo(path).Length), 1, 140_000);
    }

    private sealed class FakeUpdates : IUpdateService
    {
        public event EventHandler? StatusChanged;

        public string? CurrentVersion => "1.0.0";

        public UpdateStatus Status { get; init; } = new() { Phase = UpdatePhase.Idle };

        public bool AutomaticChecks { get; set; }

        public bool IsRestarting => false;

        public void Start() => StatusChanged?.Invoke(this, EventArgs.Empty);

        public Task CheckAsync() => Task.CompletedTask;

        public Task<bool> RestartToUpdateAsync() => Task.FromResult(true);

        public bool ApplyOnExit() => false;

        public void CancelRestart()
        {
        }

        public void Dispose()
        {
        }
    }
}
