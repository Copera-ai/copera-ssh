using System.Net;
using Velopack.Exceptions;

namespace CoperaSSH.Updates.Tests;

public sealed class UpdateServiceTests
{
    private readonly ManualTime _time = new();
    private readonly List<string> _events = [];
    private Func<Task<bool>> _prepare = () => Task.FromResult(true);

    [Fact]
    public async Task A_development_build_never_checks()
    {
        var engine = new FakeEngine { IsInstalled = false };
        using var service = Create(engine);
        service.Start();
        await service.CheckAsync();

        Assert.Equal(UpdatePhase.Unavailable, service.Status.Phase);
        Assert.Equal(0, engine.Checks);
        Assert.Equal(0, _time.PendingTimers);
        Assert.False(service.ApplyOnExit());
    }

    [Fact]
    public void The_real_engine_is_unavailable_when_not_installed()
    {
        using var service = new UpdateService(() => Task.FromResult(true), () => { }, "http://127.0.0.1:1");
        Assert.Equal(UpdatePhase.Unavailable, service.Status.Phase);
        Assert.Null(service.CurrentVersion);
    }

    [Fact]
    public async Task Checks_after_30_seconds_and_then_hourly()
    {
        var engine = new FakeEngine();
        using var service = Create(engine);
        service.Start();
        service.Start();
        await _time.AdvanceAsync(TimeSpan.FromSeconds(29));
        Assert.Equal(0, engine.Checks);
        await _time.AdvanceAsync(TimeSpan.FromSeconds(1));
        await ManualTime.WaitUntil(() => engine.Checks == 1);
        await _time.AdvanceAsync(TimeSpan.FromMinutes(59));
        Assert.Equal(1, engine.Checks);
        await _time.AdvanceAsync(TimeSpan.FromMinutes(1));
        await ManualTime.WaitUntil(() => engine.Checks == 2);
        await ManualTime.WaitUntil(() => _time.PendingTimers == 1);

        service.Dispose();
        await ManualTime.WaitUntil(() => _time.PendingTimers == 0);
    }

    [Fact]
    public async Task Automatic_checks_can_be_turned_off_and_manual_ones_still_work()
    {
        var engine = new FakeEngine();
        using var service = Create(engine);
        service.AutomaticChecks = false;
        service.Start();
        await _time.AdvanceAsync(UpdateService.FirstCheckDelay);
        await ManualTime.WaitUntil(() => _time.PendingTimers == 1);
        Assert.Equal(0, engine.Checks);

        await service.CheckAsync();
        Assert.Equal(1, engine.Checks);
        Assert.Equal(UpdatePhase.UpToDate, service.Status.Phase);
        Assert.Equal(_time.GetUtcNow(), service.Status.LastChecked);
        Assert.False(service.Status.NoFeedYet);
    }

    [Fact]
    public async Task Goes_through_checking_downloading_and_ready_without_installing()
    {
        var engine = Newer();
        engine.Download = progress =>
        {
            progress(40);
            progress(100);
            return Task.CompletedTask;
        };
        using var service = Create(engine);
        var seen = new List<(UpdatePhase, int)>();
        service.StatusChanged += (_, _) => seen.Add((service.Status.Phase, service.Status.Progress));
        await service.CheckAsync();

        Assert.Equal(
            [(UpdatePhase.Checking, 0), (UpdatePhase.Downloading, 0), (UpdatePhase.Downloading, 40), (UpdatePhase.Downloading, 100), (UpdatePhase.ReadyToRestart, 100)],
            seen);
        Assert.Equal("1.1.0", service.Status.Version);
        Assert.Empty(engine.Installs);
        Assert.Empty(_events);

        await service.CheckAsync();
        Assert.Equal(1, engine.Checks);
    }

    [Fact]
    public async Task Two_checks_at_once_are_one()
    {
        var answer = new TaskCompletionSource<IUpdatePackage?>();
        var engine = new FakeEngine { Check = () => answer.Task };
        using var service = Create(engine);
        var first = service.CheckAsync();
        var second = service.CheckAsync();
        answer.SetResult(null);
        await Task.WhenAll(first, second);
        Assert.Equal(1, engine.Checks);
    }

    [Fact]
    public async Task A_missing_feed_is_no_feed_yet()
    {
        var engine = new FakeEngine { Check = () => throw Http(HttpStatusCode.NotFound) };
        using var service = Create(engine);
        await service.CheckAsync();
        Assert.Equal(UpdatePhase.UpToDate, service.Status.Phase);
        Assert.True(service.Status.NoFeedYet);

        engine.Check = () => Task.FromResult<IUpdatePackage?>(null);
        await service.CheckAsync();
        Assert.False(service.Status.NoFeedYet);
    }

    [Fact]
    public async Task Being_offline_is_an_error_that_the_next_check_clears()
    {
        var engine = new FakeEngine { Check = () => throw new HttpRequestException("offline") };
        using var service = Create(engine);
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.Failed, UpdateFailure.CheckFailed), (service.Status.Phase, service.Status.Failure));
        Assert.Null(service.Status.LastChecked);

        engine.Check = () => Task.FromResult<IUpdatePackage?>(null);
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.UpToDate, UpdateFailure.None), (service.Status.Phase, service.Status.Failure));
    }

    public static TheoryData<Exception, UpdateFailure> DownloadErrors => new()
    {
        { Http(HttpStatusCode.NotFound), UpdateFailure.PackageMissing },
        { new AggregateException(Http(HttpStatusCode.NotFound)), UpdateFailure.PackageMissing },
        { Http(HttpStatusCode.BadGateway), UpdateFailure.DownloadFailed },
        { new ChecksumFailedException("package.nupkg"), UpdateFailure.PackageDamaged },
        { new IOException("disk full"), UpdateFailure.DownloadFailed },
    };

    [Theory]
    [MemberData(nameof(DownloadErrors))]
    public async Task A_failed_download_is_an_error_and_never_up_to_date(Exception error, UpdateFailure failure)
    {
        var engine = Newer();
        engine.Download = _ => throw error;
        using var service = Create(engine);
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.Failed, failure, "1.1.0"), (service.Status.Phase, service.Status.Failure, service.Status.Version));
        Assert.False(service.ApplyOnExit());
        Assert.Empty(engine.Installs);

        engine.Download = _ => Task.CompletedTask;
        await service.CheckAsync();
        Assert.Equal(UpdatePhase.ReadyToRestart, service.Status.Phase);
    }

    [Fact]
    public async Task Restart_starts_the_updater_only_from_the_exit_and_once()
    {
        var engine = Newer();
        engine.Install = () => _events.Add("install");
        using var service = Create(engine);
        await service.CheckAsync();

        Assert.True(await service.RestartToUpdateAsync());
        Assert.Equal(["prepare", "exit"], _events);
        Assert.Empty(engine.Installs); // The exit has its own last check, which can still keep the app open.
        Assert.True(service.IsRestarting);

        Assert.True(service.ApplyOnExit());
        Assert.True(service.ApplyOnExit());
        Assert.Equal(["prepare", "exit", "install"], _events);
        Assert.Equal([("1.1.0", true)], engine.Installs);
    }

    [Fact]
    public async Task Keep_open_cancels_the_restart_and_the_update_stays_ready()
    {
        var engine = Newer();
        using var service = Create(engine);
        await service.CheckAsync();
        Assert.True(await service.RestartToUpdateAsync());
        service.CancelRestart();
        Assert.False(service.IsRestarting);
        Assert.Empty(engine.Installs);
        Assert.Equal(UpdatePhase.ReadyToRestart, service.Status.Phase);

        Assert.True(service.ApplyOnExit()); // Closed for good, later: nobody asked for the app to come back.
        Assert.Equal([("1.1.0", false)], engine.Installs);
    }

    [Fact]
    public async Task A_normal_exit_installs_without_reopening()
    {
        var engine = Newer();
        using var service = Create(engine);
        await service.CheckAsync();
        Assert.True(service.ApplyOnExit());
        Assert.Equal([("1.1.0", false)], engine.Installs);
        Assert.Empty(_events);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task An_app_that_must_stay_open_stops_the_install_and_it_can_be_retried(bool throws)
    {
        var engine = Newer();
        using var service = Create(engine);
        await service.CheckAsync();
        _prepare = () => throws ? throw new IOException("disk full") : Task.FromResult(false);

        Assert.False(await service.RestartToUpdateAsync());
        Assert.Equal((UpdatePhase.ReadyToRestart, UpdateFailure.NotReadyToClose), (service.Status.Phase, service.Status.Failure));
        Assert.Empty(engine.Installs);
        Assert.DoesNotContain("exit", _events);

        _prepare = () => Task.FromResult(true);
        Assert.True(await service.RestartToUpdateAsync());
        Assert.Equal(UpdateFailure.None, service.Status.Failure);
    }

    [Fact]
    public async Task An_updater_that_does_not_start_is_reported()
    {
        var engine = Newer();
        engine.Install = () => throw new FileNotFoundException("Update.exe");
        using var service = Create(engine);
        await service.CheckAsync();
        Assert.True(await service.RestartToUpdateAsync());
        Assert.False(service.ApplyOnExit());
        Assert.Equal((UpdatePhase.ReadyToRestart, UpdateFailure.InstallFailed), (service.Status.Phase, service.Status.Failure));

        engine.Install = () => { };
        Assert.True(service.ApplyOnExit()); // It can be tried again.
    }

    [Fact]
    public async Task A_download_that_is_not_verified_is_deleted_and_the_next_check_tries_again()
    {
        var engine = Newer();
        engine.Verification = () => throw new UpdateRejectedException("other files");
        using var service = Create(engine);
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.Failed, UpdateFailure.PackageRejected, "1.1.0"), (service.Status.Phase, service.Status.Failure, service.Status.Version));
        Assert.Equal(["1.1.0"], engine.Discarded);
        Assert.False(service.ApplyOnExit());

        engine.Verification = () => { };
        await service.CheckAsync();
        Assert.Equal(UpdatePhase.ReadyToRestart, service.Status.Phase);
    }

    [Fact]
    public async Task A_package_changed_while_it_waited_stops_the_restart_before_anything_is_asked()
    {
        var engine = Newer();
        using var service = Create(engine);
        await service.CheckAsync();
        engine.Verification = () => throw new UpdateRejectedException("other files");
        Assert.False(await service.RestartToUpdateAsync());
        Assert.Equal((UpdatePhase.Failed, UpdateFailure.PackageRejected), (service.Status.Phase, service.Status.Failure));
        Assert.Empty(_events);
        Assert.Equal(["1.1.0"], engine.Discarded);
    }

    [Fact]
    public async Task A_package_rejected_at_the_exit_is_not_installed_and_is_deleted()
    {
        var engine = Newer();
        using var service = Create(engine);
        await service.CheckAsync();
        engine.Install = () => throw new UpdateRejectedException("other files");
        Assert.False(service.ApplyOnExit());
        Assert.Empty(engine.Installs);
        Assert.Equal(["1.1.0"], engine.Discarded);
    }

    [Fact]
    public async Task An_update_that_cannot_be_verified_offline_waits_for_the_feed()
    {
        var engine = new FakeEngine { Pending = new FakePackage("1.0.5"), Verification = () => throw new NoSignedFeedException() };
        engine.Install = engine.Verification;
        using var service = Create(engine);
        Assert.False(await service.RestartToUpdateAsync());
        Assert.Equal((UpdatePhase.ReadyToRestart, UpdateFailure.CheckFailed), (service.Status.Phase, service.Status.Failure));
        Assert.False(service.ApplyOnExit());
        Assert.Equal(UpdatePhase.ReadyToRestart, service.Status.Phase);
        Assert.Empty(engine.Discarded);
    }

    public static TheoryData<Exception, UpdateFailure> RefusedFeeds => new()
    {
        { new FeedNotTrustedException("x"), UpdateFailure.FeedNotTrusted },
        { new FeedTooNewException("x"), UpdateFailure.FeedTooNew },
    };

    [Theory]
    [MemberData(nameof(RefusedFeeds))]
    public async Task A_feed_that_is_not_accepted_says_why_and_downloads_nothing(Exception error, UpdateFailure failure)
    {
        var downloads = 0;
        var engine = new FakeEngine { Check = () => throw error, Download = _ => { downloads++; return Task.CompletedTask; } };
        using var service = Create(engine);
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.Failed, failure, 0), (service.Status.Phase, service.Status.Failure, downloads));
        engine.Check = () => Task.FromResult<IUpdatePackage?>(null);
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.UpToDate, UpdateFailure.None), (service.Status.Phase, service.Status.Failure));
    }

    [Fact]
    public async Task An_update_left_by_an_earlier_run_is_ready_at_launch()
    {
        var engine = new FakeEngine { Pending = new FakePackage("1.0.5") };
        using var service = Create(engine);
        Assert.Equal((UpdatePhase.ReadyToRestart, "1.0.5"), (service.Status.Phase, service.Status.Version));
        Assert.True(service.ApplyOnExit());
        Assert.Equal([("1.0.5", false)], engine.Installs);
    }

    [Fact]
    public async Task A_withdrawn_update_is_dropped_and_deleted()
    {
        var engine = new FakeEngine { Pending = new FakePackage("1.0.2") };
        using var service = Create(engine);
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.UpToDate, null), (service.Status.Phase, service.Status.Version));
        Assert.Equal(["1.0.2"], engine.Discarded);
        Assert.False(await service.RestartToUpdateAsync());
        Assert.False(service.ApplyOnExit());
        Assert.Empty(engine.Installs);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task An_update_left_by_an_earlier_run_is_checked_at_launch(bool automatic)
    {
        var engine = new FakeEngine { Pending = new FakePackage("1.0.2"), Listed = _ => Task.FromResult(false) };
        using var service = Create(engine);
        service.AutomaticChecks = automatic;
        service.Start();
        await ManualTime.WaitUntil(() => service.Status.Phase == (automatic ? UpdatePhase.UpToDate : UpdatePhase.Idle)
            && engine.Discarded.Count == 1); // The clock did not move.
        Assert.Null(service.Status.Version);
        Assert.Equal(["1.0.2"], engine.Discarded);
        Assert.Equal(automatic ? 1 : 0, engine.Checks);
        Assert.False(service.ApplyOnExit());
    }

    [Fact]
    public async Task Launch_does_not_wait_for_the_feed_and_offline_keeps_the_update()
    {
        var answer = new TaskCompletionSource<bool>();
        var asked = 0;
        var engine = new FakeEngine { Pending = new FakePackage("1.0.2"), Listed = _ => { asked++; return answer.Task; } };
        using var service = Create(engine);
        service.Start(); // Returns with the question still open.
        await ManualTime.WaitUntil(() => asked == 1);
        Assert.Equal(1, _time.PendingTimers);
        answer.SetException(new HttpRequestException("offline"));
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.ReadyToRestart, "1.0.2"), (service.Status.Phase, service.Status.Version));
        Assert.Empty(engine.Discarded);
        Assert.True(service.ApplyOnExit());
    }

    [Fact]
    public async Task With_automatic_checks_off_a_ready_update_is_still_compared_and_nothing_new_is_downloaded()
    {
        var engine = Newer();
        var asked = 0;
        var isListed = true;
        engine.Listed = _ => { asked++; return Task.FromResult(isListed); };
        using var service = Create(engine);
        await service.CheckAsync(); // By hand: 1.1.0 is ready.
        service.AutomaticChecks = false;
        service.Start();
        await _time.AdvanceAsync(UpdateService.FirstCheckDelay);
        await ManualTime.WaitUntil(() => asked > 0 && _time.PendingTimers == 1);
        Assert.Equal(UpdatePhase.ReadyToRestart, service.Status.Phase);

        isListed = false;
        engine.Check = () => Task.FromResult<IUpdatePackage?>(new FakePackage("1.2.0"));
        await _time.AdvanceAsync(UpdateService.CheckInterval);
        await ManualTime.WaitUntil(() => service.Status.Phase == UpdatePhase.Idle && _time.PendingTimers == 1);
        Assert.Equal(["1.1.0"], engine.Discarded);
        await _time.AdvanceAsync(UpdateService.CheckInterval);
        await ManualTime.WaitUntil(() => _time.PendingTimers == 1);
        Assert.Equal(1, engine.Checks);
        Assert.False(service.ApplyOnExit());
    }

    [Fact]
    public async Task A_manual_check_during_a_scheduled_comparison_still_looks_for_a_new_version()
    {
        var answer = new TaskCompletionSource<bool>();
        var engine = new FakeEngine
        {
            Pending = new FakePackage("1.0.2"),
            Listed = _ => answer.Task,
            Check = () => Task.FromResult<IUpdatePackage?>(new FakePackage("1.2.0")),
        };
        using var service = Create(engine);
        service.AutomaticChecks = false;
        service.Start();
        var manual = service.CheckAsync();
        answer.SetResult(false);
        await manual;
        Assert.Equal((UpdatePhase.ReadyToRestart, "1.2.0"), (service.Status.Phase, service.Status.Version));
    }

    [Fact]
    public async Task The_hourly_check_replaces_a_withdrawn_update_with_the_fixed_one()
    {
        var engine = Newer();
        using var service = Create(engine);
        await service.CheckAsync();
        engine.Check = () => Task.FromResult<IUpdatePackage?>(new FakePackage("1.2.0"));
        service.Start();
        await _time.AdvanceAsync(UpdateService.FirstCheckDelay);
        await ManualTime.WaitUntil(() => service.Status is { Phase: UpdatePhase.ReadyToRestart, Version: "1.2.0" });
        Assert.True(service.ApplyOnExit());
        Assert.Equal([("1.2.0", false)], engine.Installs);
    }

    [Fact]
    public async Task A_ready_update_that_is_still_listed_stays_when_there_is_a_newer_one()
    {
        var engine = Newer();
        using var service = Create(engine);
        await service.CheckAsync();
        engine.Check = () => Task.FromResult<IUpdatePackage?>(new FakePackage("1.2.0"));
        engine.Listed = _ => Task.FromResult(true);
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.ReadyToRestart, "1.1.0"), (service.Status.Phase, service.Status.Version));
        Assert.Empty(engine.Discarded);
    }

    public static TheoryData<Exception> UnreadFeeds => new() { new HttpRequestException("offline"), Http(HttpStatusCode.NotFound), new System.Text.Json.JsonException() };

    [Theory]
    [MemberData(nameof(UnreadFeeds))]
    public async Task A_feed_that_cannot_be_read_withdraws_nothing(Exception error)
    {
        var engine = new FakeEngine { Pending = new FakePackage("1.0.2"), Listed = _ => throw error };
        using var service = Create(engine);
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.ReadyToRestart, UpdateFailure.None), (service.Status.Phase, service.Status.Failure));
        Assert.Empty(engine.Discarded);
        Assert.True(service.ApplyOnExit());
    }

    [Fact]
    public async Task A_withdrawal_found_while_the_app_is_closing_comes_too_late()
    {
        var answer = new TaskCompletionSource<bool>();
        var engine = new FakeEngine { Pending = new FakePackage("1.0.2"), Listed = _ => answer.Task };
        using var service = Create(engine);
        var check = service.CheckAsync();
        Assert.True(await service.RestartToUpdateAsync());
        answer.SetResult(false);
        await check;
        Assert.Empty(engine.Discarded);
        Assert.True(service.ApplyOnExit()); // Otherwise the app would close and not come back.
        Assert.Equal([("1.0.2", true)], engine.Installs);
    }

    [Fact]
    public async Task A_withdrawal_found_while_the_user_is_asked_stops_the_restart()
    {
        var engine = new FakeEngine { Pending = new FakePackage("1.0.2") };
        using var service = Create(engine);
        _prepare = async () =>
        {
            await service.CheckAsync();
            return true;
        };
        Assert.False(await service.RestartToUpdateAsync());
        Assert.False(service.IsRestarting);
        Assert.DoesNotContain("exit", _events);
    }

    private static FakeEngine Newer() => new() { Check = () => Task.FromResult<IUpdatePackage?>(new FakePackage("1.1.0")) };

    private static HttpRequestException Http(HttpStatusCode status) => new("failed", null, status);

    /// <summary>Without a synchronization context, so events arrive in order on the thread that raised them.</summary>
    private UpdateService Create(FakeEngine engine)
    {
        var previous = SynchronizationContext.Current;
        SynchronizationContext.SetSynchronizationContext(null);
        try
        {
            return new UpdateService(
                engine,
                () =>
                {
                    _events.Add("prepare");
                    return _prepare();
                },
                () => _events.Add("exit"),
                log: null,
                _time);
        }
        finally
        {
            SynchronizationContext.SetSynchronizationContext(previous);
        }
    }
}
