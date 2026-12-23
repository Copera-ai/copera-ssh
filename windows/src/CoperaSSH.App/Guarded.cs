namespace CoperaSSH.App;

/// <summary>Event handlers that wait for something: an exception out of an <c>async void</c> would end the app.</summary>
internal static class Guarded
{
    /// <summary>Runs the body of a handler. A failure costs what the user just did and goes to the crash log.</summary>
    public static async void Run(Func<Task> handler)
    {
        try
        {
            await handler();
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            Program.ReportCrash(exception);
        }
    }
}
