using System.Globalization;
using CoperaSSH.Api;

namespace CoperaSSH.Desktop;

/// <summary>The line under the name of a device.</summary>
public static class DeviceText
{
    public static string Describe(ApiDevice device, DateTimeOffset now)
    {
        ArgumentNullException.ThrowIfNull(device);
        List<string> parts =
        [
            device.Platform switch { ApiPlatform.Macos => "macOS", ApiPlatform.Windows => "Windows", _ => "Other" },
        ];
        if (device.AppVersion is { } version)
        {
            parts.Add($"version {version}");
        }

        if (!device.Current && DateTimeOffset.TryParse(device.LastSeenAt, CultureInfo.InvariantCulture, out var seen))
        {
            parts.Add($"last seen {Ago(now - seen)}");
        }

        if (!device.HasGrant)
        {
            parts.Add("not approved");
        }

        return string.Join(" · ", parts);
    }

    /// <summary>The clocks of two computers differ: the future is now.</summary>
    internal static string Ago(TimeSpan time) => time switch
    {
        { TotalMinutes: < 1 } => "just now",
        { TotalHours: < 1 } => $"{AccountText.Count((int)time.TotalMinutes, "minute")} ago",
        { TotalDays: < 1 } => $"{AccountText.Count((int)time.TotalHours, "hour")} ago",
        _ => $"{AccountText.Count((int)time.TotalDays, "day")} ago",
    };
}
