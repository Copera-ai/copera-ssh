using System.Collections.Concurrent;
using System.ComponentModel;
using System.Diagnostics;
using CoperaSSH.Api;
using CoperaSSH.Smoke;

if (!OperatingSystem.IsWindows() && !OperatingSystem.IsMacOS())
{
    Console.Error.WriteLine("It runs on Windows and macOS.");
    return 2;
}

SmokeOptions options;
SmokeFolder folder;
try
{
    options = SmokeOptions.Parse(args);
    folder = SmokeTerminal.IsInteractive
        ? new SmokeFolder(options.DataFolder)
        : throw new FormatException("Run it in a terminal of your own. It asks for a recovery key, or shows one, and does not do that redirected.");
}
catch (FormatException exception)
{
    Console.Error.WriteLine(exception.Message);
    Console.Error.WriteLine();
    Console.Error.WriteLine(SmokeOptions.Usage);
    return 2;
}

if (options.IsProduction && SmokeTerminal.Ask("This writes to production. Type production to go on:") != "production")
{
    return 2;
}

// The first Ctrl+C stops the run and still deletes what it made; the second one ends the program at once.
using var stop = new CancellationTokenSource();
Console.CancelKeyPress += (_, key) =>
{
    key.Cancel = !stop.IsCancellationRequested;
    stop.Cancel();
};

var terminal = new SmokeTerminal(stop.Token);
var run = new SmokeRun(
    options.Configuration, folder, name => SmokeStores.Open(folder.Of(name), line => terminal.Line("      " + line)),
    new SystemBrowser(options, terminal), terminal);
return SmokeThread.Run(() => run.RunAsync(stop.Token)) ? 0 : 1;

namespace CoperaSSH.Smoke
{
    /// <summary>Opens the sign-in page, of the chosen Copera only, or prints its link.</summary>
    internal sealed class SystemBrowser(SmokeOptions options, ISmokeTerminal terminal) : IBrowserLauncher
    {
        public Task<bool> OpenAsync(Uri url)
        {
            if (url.GetLeftPart(UriPartial.Authority) != options.Configuration.Origin)
            {
                return Task.FromResult(false);
            }

            if (options.ShowsLink)
            {
                // Of use only to this process: the code it leads to needs the verifier, which stays in memory.
                terminal.Line(url.AbsoluteUri);
                return Task.FromResult(true);
            }

            try
            {
                using var process = Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true });
                return Task.FromResult(true);
            }
            catch (Win32Exception)
            {
                return Task.FromResult(false);
            }
        }
    }

    /// <summary>One thread that every continuation comes back to, as the pairing flows expect of a UI thread.</summary>
    internal sealed class SmokeThread : SynchronizationContext
    {
        private readonly BlockingCollection<(SendOrPostCallback Callback, object? State)> _queue = [];

        internal static T Run<T>(Func<Task<T>> work)
        {
            var thread = new SmokeThread();
            SetSynchronizationContext(thread);
            var task = work();
            task.ContinueWith(_ => thread._queue.CompleteAdding(), TaskScheduler.Default);
            foreach (var (callback, state) in thread._queue.GetConsumingEnumerable())
            {
                callback(state);
            }

            return task.GetAwaiter().GetResult();
        }

        public override void Post(SendOrPostCallback d, object? state)
        {
            if (!_queue.IsAddingCompleted)
            {
                _queue.Add((d, state));
            }
        }
    }
}
