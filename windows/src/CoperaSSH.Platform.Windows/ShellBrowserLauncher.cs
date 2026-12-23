using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.Versioning;
using CoperaSSH.Api;

namespace CoperaSSH.Platform.Windows;

/// <summary>Opens the sign-in page in the default browser.</summary>
[SupportedOSPlatform("windows")]
public sealed class ShellBrowserLauncher : IBrowserLauncher
{
    public Task<bool> OpenAsync(Uri url) => Task.Run(() =>
    {
        if (!CanOpen(url))
        {
            return false;
        }

        try
        {
            using var process = Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true });
            return true;
        }
        catch (Win32Exception)
        {
            return false; // No browser.
        }
    });

    /// <summary>
    /// Only web pages, because the shell would run anything else: HTTPS, or plain HTTP to this computer for a local Copera
    /// (<see cref="ApiConfiguration"/>).
    /// </summary>
    internal static bool CanOpen(Uri url) =>
        url.IsAbsoluteUri && (url.Scheme == Uri.UriSchemeHttps || (url.Scheme == Uri.UriSchemeHttp && url.IsLoopback));
}
