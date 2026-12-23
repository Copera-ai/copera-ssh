using System.Reflection;
using CoperaSSH.Api;
using CoperaSSH.Desktop;
using CoperaSSH.Platform.Windows;
using CoperaSSH.Sync;
using Microsoft.UI.Xaml;

namespace CoperaSSH.App;

/// <summary>The application: reads the settings and opens the one window.</summary>
public partial class App : Application
{
    private readonly LaunchOptions _options;
    private readonly AppPaths _paths;
    private MainWindow? _window;
    private MemoryLocalVaults? _demo;

    internal App(LaunchOptions options, AppPaths paths)
    {
        _options = options;
        _paths = paths;
        Current = this;
        UnhandledException += (_, e) => Program.ReportCrash(e.Exception);
        InitializeComponent();
    }

#if DEBUG
    private static ApiConfiguration DefaultServer => ApiConfiguration.Development;
#else
    private static ApiConfiguration DefaultServer => ApiConfiguration.Production;
#endif

    public static new App? Current { get; private set; }

    /// <summary>Without the commit that the build appends.</summary>
    public static string Version { get; } =
        typeof(App).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion.Split('+')[0] ?? "0.0.0";

    internal void BringToFront() => _window?.DispatcherQueue.TryEnqueue(() => _window.BringToFront());

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        _window = new MainWindow(_options, _paths, OpenAccount());
        _window.Activate();
        Guarded.Run(async () =>
        {
            if (_demo is not null)
            {
                await DemoData.PopulateAsync(_demo);
            }

            await _window.StartAsync();
        });
    }

    private AccountServices OpenAccount()
    {
        if (_options.IsDemo)
        {
            _demo = MemoryLocalVaults.WithPersonal();
            return new AccountServices(new LocalVaultStore(() => _demo, () => { }));
        }

        var storage = new WindowsStorage(_paths.DataRoot, new UpdateLog(_paths.Logs, "storage.log").Write);
        var api = new ApiClient(_options.Server ?? ApiConfiguration.FromEnvironment(DefaultServer), storage.Tokens);
        var session = new AccountSession(api, storage.Keys, new AccountOptions(storage.AccountCacheDirectory, Version));
        return new AccountServices(LocalVaultStore.OnDisk(storage.LocalVaultDirectory, storage.LocalVaultKey), session, new ShellBrowserLauncher())
        {
            MoveJournalPath = Path.Combine(_paths.DataRoot, "move.json"),
        };
    }
}
