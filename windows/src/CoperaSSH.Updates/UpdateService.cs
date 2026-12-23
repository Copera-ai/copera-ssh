using System.Net;
using Velopack.Exceptions;

namespace CoperaSSH.Updates;

/// <summary>
/// Checks the feed 30 seconds after <see cref="Start"/> and then hourly, downloads in the background, and installs only when
/// the user asks or the app exits. An update that waits to be installed is compared with the feed at once and on every
/// scheduled check, even when automatic checks are off, and dropped if it was withdrawn. The updater starts only when the app
/// is past its last save and really going away.
/// </summary>
public sealed class UpdateService : IUpdateService
{
    public static readonly TimeSpan FirstCheckDelay = TimeSpan.FromSeconds(30);
    public static readonly TimeSpan CheckInterval = TimeSpan.FromHours(1);

    private readonly IUpdateEngine _engine;
    private readonly Func<Task<bool>> _prepareToClose;
    private readonly Action _requestExit;
    private readonly Action<string>? _log;
    private readonly TimeProvider _time;
    private readonly SynchronizationContext? _context = SynchronizationContext.Current;
    private readonly CancellationTokenSource _stopped = new();
    private readonly Lock _gate = new();
    private UpdateStatus _status;
    private IUpdatePackage? _ready;
    private Task? _check;
    private bool _looksForNew;
    private bool _isHandedOver;
    private bool _started;

    /// <param name="prepareToClose">
    /// Saves what is pending and asks about open sessions and transfers; false or an exception means "stay open", and nothing
    /// is installed.
    /// </param>
    /// <param name="requestExit">Closes the app the normal way. It must be gone within a minute.</param>
    /// <param name="feedUrl">From <see cref="UpdateFeed.FromArguments"/>; null is <see cref="UpdateFeed.DefaultUrl"/>.</param>
    /// <param name="memoryFile">Keeps the newest signed feed between runs; in the app's data, not in the program folder.</param>
    /// <param name="log">Diagnostic lines, without personal data.</param>
    public UpdateService(
        Func<Task<bool>> prepareToClose,
        Action requestExit,
        string? feedUrl = null,
        string? memoryFile = null,
        Action<string>? log = null)
        : this(new VelopackEngine(feedUrl ?? UpdateFeed.DefaultUrl, memoryFile, log), prepareToClose, requestExit, log, TimeProvider.System)
    {
    }

    internal UpdateService(
        IUpdateEngine engine,
        Func<Task<bool>> prepareToClose,
        Action requestExit,
        Action<string>? log,
        TimeProvider time)
    {
        _engine = engine;
        _prepareToClose = prepareToClose;
        _requestExit = requestExit;
        _log = log;
        _time = time;
        _ready = engine.IsInstalled ? engine.Pending : null;
        _status = new UpdateStatus
        {
            Phase = !engine.IsInstalled ? UpdatePhase.Unavailable
                : _ready is null ? UpdatePhase.Idle
                : UpdatePhase.ReadyToRestart,
            Version = _ready?.Version,
        };
    }

    public event EventHandler? StatusChanged;

    public string? CurrentVersion => _engine.CurrentVersion;

    public UpdateStatus Status
    {
        get
        {
            lock (_gate)
            {
                return _status;
            }
        }
    }

    public bool AutomaticChecks { get; set; } = true;

    public void Start()
    {
        lock (_gate)
        {
            if (_started || !_engine.IsInstalled || _stopped.IsCancellationRequested)
            {
                return;
            }

            _started = true;
        }

        _ = RunScheduleAsync(_stopped.Token);
    }

    public Task CheckAsync() => CheckAsync(lookForNew: true);

    /// <param name="lookForNew">False only compares a ready update with the feed, and downloads nothing.</param>
    private Task CheckAsync(bool lookForNew)
    {
        lock (_gate)
        {
            if (_status.Phase is UpdatePhase.Unavailable || IsRestarting || _isHandedOver || (_ready is null && !lookForNew))
            {
                return Task.CompletedTask;
            }

            if (_check is { IsCompleted: false })
            {
                _looksForNew |= lookForNew; // A manual check joins a scheduled one and still gets a full answer.
            }
            else
            {
                _looksForNew = lookForNew;
                // Off the caller's thread: Velopack reads and patches files.
                _check = Task.Run(_ready is { } ready ? () => CheckReadyAsync(ready) : CheckAndDownloadAsync);
            }

            return _check;
        }
    }

    public bool IsRestarting { get; private set; }

    public async Task<bool> RestartToUpdateAsync()
    {
        IUpdatePackage? package;
        lock (_gate)
        {
            package = _ready;
        }

        if (package is null)
        {
            return false;
        }

        // Before the user is asked anything. The exit does it again.
        if (await Task.Run(() => VerifyReady(package)) is { } failure)
        {
            if (failure == UpdateFailure.PackageRejected)
            {
                Drop(package, failure);
            }
            else
            {
                Set(s => s with { Failure = failure });
            }

            return false;
        }

        // The exit checks again. This first time keeps a window that is not ready from closing at all.
        if (!await PrepareToCloseAsync(package))
        {
            Set(s => s with { Failure = UpdateFailure.NotReadyToClose });
            return false;
        }

        var isCurrent = false;
        Set(s =>
        {
            if (!ReferenceEquals(_ready, package))
            {
                return s; // Withdrawn while the user was being asked.
            }

            IsRestarting = isCurrent = true;
            return s with { Failure = UpdateFailure.None };
        });
        if (!isCurrent)
        {
            return false;
        }

        _requestExit();
        return true;
    }

    public void CancelRestart() => IsRestarting = false;

    public bool ApplyOnExit()
    {
        IUpdatePackage? package;
        lock (_gate)
        {
            if (_ready is null || _isHandedOver)
            {
                return _isHandedOver;
            }

            package = _ready;
            _isHandedOver = true; // From here on a check does not drop it.
        }

        try
        {
            _engine.InstallAfterExit(package, IsRestarting);
        }
        catch (Exception error)
        {
            lock (_gate)
            {
                _isHandedOver = false;
            }

            _log?.Invoke($"update {package.Version}: not installed: {Describe(error)}");
            if (error is UpdateRejectedException)
            {
                Drop(package, UpdateFailure.PackageRejected);
                return false;
            }

            Set(s => s with { Failure = UpdateFailure.InstallFailed });
            return false;
        }

        _log?.Invoke($"update {package.Version}: installing after exit (restart: {IsRestarting})");
        return true;
    }

    /// <summary>Stops the schedule. A download in progress just ends with the process.</summary>
    public void Dispose()
    {
        // Not disposed: the schedule may still be reading the token.
        _stopped.Cancel();
        GC.SuppressFinalize(this);
    }

    private async Task RunScheduleAsync(CancellationToken stopped)
    {
        // Left by an earlier run, and closing the app installs it. Not awaited: a slow answer does not move the schedule.
        if (Status.Phase == UpdatePhase.ReadyToRestart)
        {
            _ = CheckAsync(AutomaticChecks);
        }

        try
        {
            await Task.Delay(FirstCheckDelay, _time, stopped).ConfigureAwait(false);
            while (true)
            {
                await CheckAsync(AutomaticChecks).ConfigureAwait(false);
                await Task.Delay(CheckInterval, _time, stopped).ConfigureAwait(false);
            }
        }
        catch (OperationCanceledException)
        {
            // The app is closing.
        }
    }

    /// <summary>
    /// A ready update stays the one to install while the feed lists it; anything newer is found after the restart. Only a feed
    /// that was really read can withdraw it.
    /// </summary>
    private async Task CheckReadyAsync(IUpdatePackage ready)
    {
        try
        {
            if (await _engine.IsListedAsync(ready).ConfigureAwait(false))
            {
                Set(s => s with { LastChecked = _time.GetUtcNow() });
                return;
            }
        }
        catch (Exception error)
        {
            _log?.Invoke($"update {ready.Version}: kept, the feed could not be read: {Describe(error)}");
            return;
        }

        var isDropped = false;
        var looksForNew = false;
        Set(s =>
        {
            if (IsRestarting || _isHandedOver)
            {
                return s; // Too late: the app is closing to install it.
            }

            _ready = null;
            isDropped = true;
            looksForNew = _looksForNew;
            return s with { Phase = looksForNew ? UpdatePhase.Checking : UpdatePhase.Idle, Version = null, Progress = 0, Failure = UpdateFailure.None };
        });
        if (!isDropped)
        {
            return;
        }

        _log?.Invoke($"update {ready.Version}: withdrawn from the feed, dropped");
        Discard(ready);
        if (looksForNew)
        {
            await CheckAndDownloadAsync().ConfigureAwait(false);
        }
    }

    private async Task CheckAndDownloadAsync()
    {
        Set(s => s with { Phase = UpdatePhase.Checking, Version = null, Progress = 0, Failure = UpdateFailure.None, NoFeedYet = false });
        IUpdatePackage? package;
        try
        {
            package = await _engine.CheckAsync().ConfigureAwait(false);
        }
        catch (Exception error)
        {
            // Only while checking: later on, a 404 is a missing package.
            var noFeedYet = IsNotFound(error);
            _log?.Invoke(noFeedYet ? "no update feed yet (404)" : $"update check failed: {Describe(error)}");
            var failure = error switch
            {
                FeedNotTrustedException => UpdateFailure.FeedNotTrusted,
                FeedTooNewException => UpdateFailure.FeedTooNew,
                _ => UpdateFailure.CheckFailed,
            };
            Set(s => noFeedYet
                ? s with { Phase = UpdatePhase.UpToDate, NoFeedYet = true, LastChecked = _time.GetUtcNow() }
                : s with { Phase = UpdatePhase.Failed, Failure = failure });
            return;
        }

        if (package is null)
        {
            Set(s => s with { Phase = UpdatePhase.UpToDate, LastChecked = _time.GetUtcNow() });
            return;
        }

        _log?.Invoke($"update {package.Version}: downloading");
        Set(s => s with { Phase = UpdatePhase.Downloading, Version = package.Version, LastChecked = _time.GetUtcNow() });
        try
        {
            await _engine.DownloadAsync(package, ReportProgress).ConfigureAwait(false);
        }
        catch (Exception error)
        {
            _log?.Invoke($"update {package.Version}: download failed: {Describe(error)}");
            var failure = IsNotFound(error) ? UpdateFailure.PackageMissing
                : error is ChecksumFailedException ? UpdateFailure.PackageDamaged
                : UpdateFailure.DownloadFailed;
            Set(s => s with { Phase = UpdatePhase.Failed, Failure = failure });
            return;
        }

        if (VerifyReady(package) is { } problem)
        {
            Discard(package);
            Set(s => s with { Phase = UpdatePhase.Failed, Failure = problem });
            return;
        }

        _log?.Invoke($"update {package.Version}: ready");
        Set(s =>
        {
            _ready = package;
            return s with { Phase = UpdatePhase.ReadyToRestart, Progress = 100 };
        });
    }

    /// <summary>Null when the package on disk is the one of the signed feed.</summary>
    private UpdateFailure? VerifyReady(IUpdatePackage package)
    {
        try
        {
            _engine.Verify(package);
            return null;
        }
        catch (Exception error)
        {
            _log?.Invoke($"update {package.Version}: not verified: {Describe(error)}");
            return error is UpdateRejectedException or FileNotFoundException ? UpdateFailure.PackageRejected
                : error is NoSignedFeedException ? UpdateFailure.CheckFailed
                : UpdateFailure.InstallFailed;
        }
    }

    /// <summary>A ready update that turned out to be wrong. The next check downloads it again.</summary>
    private void Drop(IUpdatePackage package, UpdateFailure failure)
    {
        var isDropped = false;
        Set(s =>
        {
            if (!ReferenceEquals(_ready, package))
            {
                return s; // A check dropped or replaced it meanwhile.
            }

            _ready = null;
            isDropped = true;
            return s with { Phase = UpdatePhase.Failed, Failure = failure };
        });
        if (isDropped)
        {
            Discard(package);
        }
    }

    private void Discard(IUpdatePackage package)
    {
        try
        {
            _engine.Discard(package);
        }
        catch (Exception error)
        {
            _log?.Invoke($"update {package.Version}: its package could not be deleted: {Describe(error)}");
        }
    }

    private void ReportProgress(int progress) =>
        Set(s => s.Phase == UpdatePhase.Downloading ? s with { Progress = Math.Clamp(progress, 0, 100) } : s);

    private async Task<bool> PrepareToCloseAsync(IUpdatePackage package)
    {
        try
        {
            if (await _prepareToClose())
            {
                return true;
            }

            _log?.Invoke($"update {package.Version}: not installed, the app stays open");
        }
        catch (Exception error)
        {
            _log?.Invoke($"update {package.Version}: not installed, preparing to close failed: {Describe(error)}");
        }

        return false;
    }

    private void Set(Func<UpdateStatus, UpdateStatus> change)
    {
        lock (_gate)
        {
            var next = change(_status);
            if (next == _status)
            {
                return;
            }

            _status = next;
        }

        if (_context is null)
        {
            StatusChanged?.Invoke(this, EventArgs.Empty);
        }
        else
        {
            _context.Post(_ => StatusChanged?.Invoke(this, EventArgs.Empty), null);
        }
    }

    private static bool IsNotFound(Exception error) =>
        error is HttpRequestException { StatusCode: HttpStatusCode.NotFound }
        || (error is AggregateException many && many.InnerExceptions.Any(IsNotFound))
        || (error.InnerException is { } inner && IsNotFound(inner));

    /// <summary>The type and the HTTP status only: messages can carry paths with the user's name.</summary>
    private static string Describe(Exception error) =>
        error is HttpRequestException { StatusCode: { } status } ? $"HTTP {(int)status}" : error.GetType().Name;
}
