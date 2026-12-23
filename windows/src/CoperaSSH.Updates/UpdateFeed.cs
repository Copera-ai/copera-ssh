using System.Net;
using CoperaSSH.Core;

namespace CoperaSSH.Updates;

/// <summary>Where updates come from (docs/windows-release.md).</summary>
public static class UpdateFeed
{
    /// <summary>Rehearses an update from a server on this machine: <c>--update-feed http://127.0.0.1:8000</c>.</summary>
    public const string Option = "--update-feed";

    /// <summary>
    /// The fixed <c>windows-feed</c> release. Never <c>releases/latest</c>: that one belongs to the macOS app's Sparkle feed.
    /// </summary>
    public static string DefaultUrl { get; } = $"https://github.com/{AppBrand.Repository}/releases/download/windows-feed";

    /// <summary>
    /// The feed for this launch: the value of <see cref="Option"/> when it is plain http to a loopback address, otherwise
    /// <see cref="DefaultUrl"/>. Never store it: it is for one launch, and a restart after an update does not repeat it.
    /// </summary>
    public static string FromArguments(IReadOnlyList<string> args, Action<string>? log = null)
    {
        ArgumentNullException.ThrowIfNull(args);
        for (var i = 0; i < args.Count; i++)
        {
            var value = args[i] == Option ? args.ElementAtOrDefault(i + 1) ?? ""
                : args[i].StartsWith(Option + "=", StringComparison.Ordinal) ? args[i][(Option.Length + 1)..]
                : null;
            if (value is null)
            {
                continue;
            }

            if (IsLocal(value))
            {
                log?.Invoke("updates: using a local feed for this launch");
                return value.TrimEnd('/');
            }

            log?.Invoke($"updates: {Option} ignored, it takes only http and a loopback address");
            break;
        }

        return DefaultUrl;
    }

    private static bool IsLocal(string value) =>
        Uri.TryCreate(value, UriKind.Absolute, out var uri)
        && uri.Scheme == Uri.UriSchemeHttp
        && uri.UserInfo.Length == 0
        && uri.Query.Length == 0
        && uri.Fragment.Length == 0
        && (uri.Host == "localhost" || (IPAddress.TryParse(uri.DnsSafeHost, out var address) && IPAddress.IsLoopback(address)));
}
