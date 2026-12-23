using CoperaSSH.Core;
using CoperaSSH.Updates;

namespace CoperaSSH.Desktop;

/// <summary>Settings › Updates: the updater in words, and what the user can do. UI thread only.</summary>
public sealed class UpdatesModel : ObservableObject
{
    private readonly IUpdateService? _service;
    private readonly SettingsStore _settings;

    /// <param name="service"><c>null</c> with invented data: nothing is checked.</param>
    /// <param name="settings">Where the switch is kept.</param>
    public UpdatesModel(IUpdateService? service, SettingsStore settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        (_service, _settings) = (service, settings);
        if (service is not null)
        {
            service.AutomaticChecks = settings.Current.ChecksForUpdates; // Before the schedule starts.
            service.StatusChanged += (_, _) => RaisePropertyChanged(nameof(Status));
        }
    }

    /// <summary>Everything else here follows from it.</summary>
    public UpdateStatus Status => _service?.Status ?? new UpdateStatus { Phase = UpdatePhase.Unavailable };

    /// <summary>False in a build that Setup.exe did not install.</summary>
    public bool IsAvailable => Status.Phase != UpdatePhase.Unavailable;

    public bool ChecksAutomatically
    {
        get => _settings.Current.ChecksForUpdates;
        set
        {
            _settings.Update(settings => settings with { ChecksForUpdates = value });
            if (_service is not null)
            {
                _service.AutomaticChecks = value;
            }
        }
    }

    public bool CanCheck => Status.Phase is UpdatePhase.Idle or UpdatePhase.UpToDate or UpdatePhase.Failed;

    public bool CanRestart => Status.Phase == UpdatePhase.ReadyToRestart;

    /// <summary>0 to 100 during a download, else <c>null</c>.</summary>
    public int? Progress => Status.Phase == UpdatePhase.Downloading ? Status.Progress : null;

    public string Summary => Status switch
    {
        { Phase: UpdatePhase.Unavailable } => "Updates are only available in the installed app.",
        { Phase: UpdatePhase.Checking } => "Checking for updates…",
        { Phase: UpdatePhase.Downloading, Version: var version } => $"Downloading version {version}…",
        { Phase: UpdatePhase.ReadyToRestart, Version: var version } =>
            $"Version {version} is ready. It is installed when you restart or close {AppBrand.Name}.",
        { Phase: UpdatePhase.UpToDate, LastChecked: { } time } => $"{AppBrand.Name} is up to date. Last checked at {time.ToLocalTime():t}.",
        { Phase: UpdatePhase.UpToDate } => $"{AppBrand.Name} is up to date.",
        { Phase: UpdatePhase.Failed } => "",
        _ => "Not checked yet.",
    };

    public string? Error => Status.Failure switch
    {
        UpdateFailure.None or UpdateFailure.NotReadyToClose => null, // The user said no, or the failed save says why itself.
        UpdateFailure.CheckFailed => "Could not check for updates. Check your internet connection and try again.",
        UpdateFailure.PackageMissing => $"Version {Status.Version} cannot be downloaded right now. Try again later.",
        UpdateFailure.PackageDamaged => $"The download of version {Status.Version} was damaged and was not installed. Try again.",
        UpdateFailure.DownloadFailed => $"Version {Status.Version} could not be downloaded. Try again.",
        UpdateFailure.FeedNotTrusted =>
            $"The update information did not come from {AppBrand.Name}, so nothing was installed. This version goes on working.",
        UpdateFailure.FeedTooNew =>
            $"This version can no longer update itself. It goes on working. Download the current version of {AppBrand.Name} to update.",
        UpdateFailure.PackageRejected =>
            $"Version {Status.Version} was not the one {AppBrand.Name} published, so it was not installed. This version goes on working.",
        _ => "The update could not be installed. Try again.",
    };

    public Task CheckAsync() => _service?.CheckAsync() ?? Task.CompletedTask;

    /// <summary>Asks about open connections, saves, and closes the app to install.</summary>
    public Task RestartAsync() => _service?.RestartToUpdateAsync() ?? Task.CompletedTask;
}
