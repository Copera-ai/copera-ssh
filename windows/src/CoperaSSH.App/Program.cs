using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.Updates;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;

namespace CoperaSSH.App;

/// <summary>
/// Entry point. One instance per user and profile: a second launch brings the running window forward and ends.
/// </summary>
public static class Program
{
    private static AppPaths? _paths;

    [STAThread]
    private static int Main(string[] args)
    {
        InstallHooks.Build().Run(); // Before anything else: Setup.exe and the updater start the app just for this.
        LaunchOptions options;
        try
        {
            options = LaunchOptions.Parse(args);
        }
        catch (ArgumentException)
        {
            return 2; // A profile that cannot be used must not open the real data instead.
        }

        _paths = AppPaths.ForCurrentUser(options.Profile);
        AppDomain.CurrentDomain.UnhandledException += (_, e) => ReportCrash(e.ExceptionObject as Exception);
        TaskScheduler.UnobservedTaskException += (_, e) =>
        {
            ReportCrash(e.Exception);
            e.SetObserved();
        };
        WinRT.ComWrappersSupport.InitializeComWrappers();
        if (!BecomeTheInstance(options))
        {
            return 0;
        }

        Application.Start(callback =>
        {
            SynchronizationContext.SetSynchronizationContext(new UiThreadContext(DispatcherQueue.GetForCurrentThread()));
            _ = new App(options, _paths);
            GC.KeepAlive(callback);
        });
        return Environment.ExitCode;
    }

    internal static void ReportCrash(Exception? exception)
    {
        if (exception is not null && _paths is not null)
        {
            _ = CrashLog.Write(_paths.Logs, exception, App.Version, DateTimeOffset.UtcNow);
        }
    }

    private static bool BecomeTheInstance(LaunchOptions options)
    {
        var key = AppBrand.BundleId + (options.Profile is null ? "" : "." + options.Profile) + (options.IsDemo ? ".demo" : "");
        var instance = AppInstance.FindOrRegisterForKey(key);
        if (instance.IsCurrent)
        {
            instance.Activated += (_, _) => App.Current?.BringToFront();
            return true;
        }

        // Only the running instance may take the foreground when it handles this launch.
        _ = Native.AllowSetForegroundWindow(instance.ProcessId);
        var activation = AppInstance.GetCurrent().GetActivatedEventArgs();
        // Off this thread: waiting for it here would block the call it needs.
        Task.Run(() => instance.RedirectActivationToAsync(activation).AsTask()).Wait();
        return false;
    }
}
