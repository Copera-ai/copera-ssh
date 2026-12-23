using System.Globalization;
using System.Text;
using CoperaSSH.Core;

namespace CoperaSSH.Desktop;

/// <summary>
/// One file per crash in the logs folder. It holds types, method names and versions only: an exception message or a path
/// could carry an address, a user name or worse.
/// </summary>
public static class CrashLog
{
    private const int MaxDepth = 8;

    public static string? Write(string logsDirectory, Exception exception, string appVersion, DateTimeOffset now)
    {
        try
        {
            Directory.CreateDirectory(logsDirectory);
            var path = Path.Combine(
                logsDirectory, string.Create(CultureInfo.InvariantCulture, $"crash-{now.UtcDateTime:yyyyMMdd-HHmmss-fff}.log"));
            File.WriteAllText(path, Format(exception, appVersion, now));
            return path;
        }
        catch (Exception failure) when (failure is IOException or UnauthorizedAccessException)
        {
            return null; // Reporting a crash must never throw.
        }
    }

    public static string Format(Exception exception, string appVersion, DateTimeOffset now)
    {
        var text = new StringBuilder();
        text.Append(CultureInfo.InvariantCulture, $"{AppBrand.Name} crash report\n");
        text.Append(CultureInfo.InvariantCulture, $"time: {now.UtcDateTime:O}\n");
        text.Append(CultureInfo.InvariantCulture, $"app: {appVersion}\n");
        text.Append(CultureInfo.InvariantCulture, $"os: {Environment.OSVersion.VersionString}\n");
        text.Append(CultureInfo.InvariantCulture, $"runtime: {Environment.Version}\n");
        var depth = 0;
        for (var current = exception; current is not null && depth < MaxDepth; current = current.InnerException, depth++)
        {
            text.Append(CultureInfo.InvariantCulture, $"\n[{depth}] {current.GetType().FullName} (HResult 0x{current.HResult:X8})\n");
            foreach (var line in (current.StackTrace ?? "").Split('\n', StringSplitOptions.RemoveEmptyEntries))
            {
                text.Append("  ").Append(WithoutFile(line.Trim())).Append('\n');
            }
        }

        return text.ToString();
    }

    /// <summary>Drops <c> in C:\path\file.cs:line 12</c>.</summary>
    private static string WithoutFile(string frame)
    {
        var marker = frame.IndexOf(" in ", StringComparison.Ordinal);
        return marker >= 0 ? frame[..marker] : frame;
    }
}
