using CoperaSSH.Core;

namespace CoperaSSH.Desktop;

/// <summary>
/// Where the app keeps its data: <c>%LOCALAPPDATA%\(name) Data</c>, outside the install folder, which updates empty.
/// </summary>
public sealed record AppPaths(string DataRoot)
{
    public string Logs => Path.Combine(DataRoot, "logs");

    public string Settings => Path.Combine(DataRoot, "settings.json");

    /// <summary>The newest signed update feed this computer has seen.</summary>
    public string UpdateFeed => Path.Combine(DataRoot, "updates.signed");

    public string WebView => Path.Combine(DataRoot, "webview");

    /// <param name="profile">A test profile gets its own folder inside, and nothing of the default one.</param>
    public static AppPaths ForCurrentUser(string? profile)
    {
        var root = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), $"{AppBrand.Name} Data");
        return new AppPaths(profile is null ? root : Path.Combine(root, "profile-" + profile));
    }
}
