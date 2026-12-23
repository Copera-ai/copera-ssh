namespace CoperaSSH.Updates;

/// <summary>Automatic updates as the app's screens see them. Members are safe to call from any thread.</summary>
public interface IUpdateService : IDisposable
{
    /// <summary>The installed version; null in a development build.</summary>
    string? CurrentVersion { get; }

    UpdateStatus Status { get; }

    /// <summary>Raised on the synchronization context the service was created on (the UI thread).</summary>
    event EventHandler? StatusChanged;

    /// <summary>
    /// The scheduled checks for new versions (30 seconds after <see cref="Start"/>, then hourly). A manual check always works.
    /// When false, a ready update is still compared with the feed, so a withdrawn one is dropped. Set it before <see cref="Start"/>.
    /// </summary>
    bool AutomaticChecks { get; set; }

    /// <summary>Starts the schedule, and at once compares a ready update with the feed. Does not wait. Call once, when the main window is up.</summary>
    void Start();

    /// <summary>Checks now and downloads a newer version, or drops a ready one that was withdrawn from the feed. Never throws: the result is in <see cref="Status"/>.</summary>
    Task CheckAsync();

    /// <summary>
    /// "Restart to update": prepares the app to close and asks it to exit. Nothing is installed yet: the exit does that with
    /// <see cref="ApplyOnExit"/>, or gives it up with <see cref="CancelRestart"/>. Returns false, with the reason in
    /// <see cref="Status"/>, when the app has to stay open.
    /// </summary>
    Task<bool> RestartToUpdateAsync();

    /// <summary>The exit that is under way is one of <see cref="RestartToUpdateAsync"/>.</summary>
    bool IsRestarting { get; }

    /// <summary>
    /// Starts the updater, which waits for this process to end, installs a ready update and, after "Restart to update", opens
    /// the new version. Call it at the point of no return: after the last save worked and with nothing left that can keep the
    /// app open. Returns false when there was nothing to install or the updater did not start. Not for a Windows sign-out or
    /// shutdown: the updater would be killed half way, and the update is still ready at the next launch.
    /// </summary>
    bool ApplyOnExit();

    /// <summary>The app stays open after all. The update stays ready.</summary>
    void CancelRestart();
}
