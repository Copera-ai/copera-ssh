namespace CoperaSSH.Terminal;

/// <summary>Where the browser control finds the page, and what it may load.</summary>
public static class TerminalPage
{
    /// <summary>
    /// Mapped by the app to <see cref="Folder"/>. <c>.example</c> is reserved and never resolves, so nothing on the
    /// network can answer for it.
    /// </summary>
    public const string HostName = "terminal.example";

    public static Uri Address { get; } = new($"https://{HostName}/index.html");

    public static string Folder => Path.Join(AppContext.BaseDirectory, "terminal");

    /// <summary>For the source of a message and the target of a navigation: only the page itself.</summary>
    public static bool IsPage(string address) =>
        Uri.TryCreate(address, UriKind.Absolute, out var uri) && uri == Address;
}

/// <summary>The browser control, as <see cref="TerminalBridge"/> sees it.</summary>
public interface ITerminalPage
{
    /// <summary>Sends a JSON message to the page (<c>PostWebMessageAsJson</c>). Called on the UI thread.</summary>
    void Post(string json);
}
