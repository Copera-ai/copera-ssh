using Microsoft.UI.Dispatching;

namespace CoperaSSH.App;

/// <summary>
/// Brings work back to the UI thread. An exception out of a posted callback ends the app without passing through
/// <c>Application.UnhandledException</c>, so it is written to the crash log here, on its way out.
/// </summary>
internal sealed class UiThreadContext(DispatcherQueue queue) : SynchronizationContext
{
    public override void Post(SendOrPostCallback d, object? state)
    {
        ArgumentNullException.ThrowIfNull(d);
        _ = queue.TryEnqueue(() =>
        {
            try
            {
                d(state);
            }
            catch (Exception exception) when (Report(exception))
            {
                throw; // Never reached: the filter only looks.
            }
        });
    }

    public override void Send(SendOrPostCallback d, object? state) => throw new NotSupportedException();

    public override SynchronizationContext CreateCopy() => new UiThreadContext(queue);

    private static bool Report(Exception exception)
    {
        Program.ReportCrash(exception);
        return false;
    }
}
