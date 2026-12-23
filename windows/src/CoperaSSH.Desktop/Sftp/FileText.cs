using System.Globalization;
using CoperaSSH.Sftp;

namespace CoperaSSH.Desktop;

/// <summary>How the panes and the transfers write sizes, dates and states.</summary>
public static class FileText
{
    private const string Unknown = "--";
    private static readonly string[] Units = ["KB", "MB", "GB", "TB", "PB"];

    public static string TitleOf(BrowserSortKey key) => key switch
    {
        BrowserSortKey.Date => "Date modified",
        _ => key.ToString(),
    };

    public static string TitleOf(BrowserAction action, bool showsHidden) => action switch
    {
        BrowserAction.CopyToTarget => "Copy to other pane",
        BrowserAction.NewFolder => "New folder",
        BrowserAction.ToggleHiddenFiles => showsHidden ? "Hide hidden files" : "Show hidden files",
        BrowserAction.EditPermissions => "Edit permissions",
        BrowserAction.SelectAll => "Select all",
        BrowserAction.Close => "Close pane",
        _ => action.ToString(),
    };

    public static string Size(FileEntry entry)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return entry.IsNavigable ? Unknown : Bytes(entry.Size);
    }

    /// <summary><c>999 bytes</c>, <c>9.4 KB</c>, <c>150 KB</c>: thousands, as servers and disks count.</summary>
    public static string Bytes(long count)
    {
        if (count < 1000)
        {
            return count == 1 ? "1 byte" : $"{count} bytes";
        }

        var (value, unit) = (count / 1000.0, 0);
        while (value >= 999.95 && unit < Units.Length - 1)
        {
            (value, unit) = (value / 1000, unit + 1);
        }

        return $"{value.ToString(value < 99.95 ? "F1" : "F0", CultureInfo.CurrentCulture)} {Units[unit]}";
    }

    public static string Date(DateTimeOffset? date) => date?.ToLocalTime().ToString("g", CultureInfo.CurrentCulture) ?? Unknown;

    public static string Kind(FileEntry entry)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return entry.Kind switch
        {
            FileKind.Directory => "Folder",
            FileKind.Link => entry.TargetIsDirectory ? "Link to folder" : "Link",
            FileKind.Other => "Special",
            _ => Extension(entry.Name) is { Length: > 0 } extension ? $"{extension.ToUpperInvariant()} file" : "File",
        };
    }

    /// <summary>Without the dot; empty for a dot file such as <c>.bashrc</c>.</summary>
    public static string Extension(string name)
    {
        ArgumentNullException.ThrowIfNull(name);
        var dot = name.LastIndexOf('.');
        return dot > 0 ? name[(dot + 1)..] : "";
    }

    /// <summary>The line below a name: permissions, and where a link leads.</summary>
    public static string Permissions(FileEntry entry)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return string.IsNullOrEmpty(entry.LinkTarget) ? entry.PermissionsText : $"{entry.PermissionsText} → {entry.LinkTarget}".TrimStart();
    }

    /// <summary>What a screen reader says for a row.</summary>
    public static string Describe(FileEntry entry)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return entry.IsNavigable ? $"{entry.Name}, {Kind(entry)}" : $"{entry.Name}, {Kind(entry)}, {Bytes(entry.Size)}";
    }

    /// <summary><c>8 s left</c>, <c>3 min 05 s left</c>, <c>1 h 02 min left</c>.</summary>
    public static string TimeLeft(TimeSpan time)
    {
        var seconds = (long)Math.Ceiling(Math.Max(0, time.TotalSeconds));
        return seconds switch
        {
            < 60 => $"{seconds} s left",
            < 3600 => $"{seconds / 60} min {seconds % 60:00} s left",
            _ => $"{seconds / 3600} h {seconds % 3600 / 60:00} min left",
        };
    }

    public static string Status(TransferProgress transfer)
    {
        ArgumentNullException.ThrowIfNull(transfer);
        switch (transfer.State)
        {
            case TransferState.Queued:
                return "Waiting";
            case TransferState.Completed:
                var (links, others) = (transfer.Notes.SkippedLinks.Count, transfer.Notes.SkippedOthers.Count);
                List<string> skipped = [];
                if (links > 0)
                {
                    skipped.Add(AccountText.Count(links, "link"));
                }

                if (others > 0)
                {
                    skipped.Add(AccountText.Count(others, "special file")); // Devices, sockets and pipes.
                }

                return (transfer.BytesTotal > 0 ? $"Done · {Bytes(transfer.BytesTotal)}" : "Done")
                    + (skipped.Count > 0 ? $" · {string.Join(" and ", skipped)} skipped" : "");
            case TransferState.Skipped:
                return "Skipped (already there)";
            case TransferState.Failed:
                return transfer.Failure?.Message ?? "Failed";
            case TransferState.Cancelled:
                return "Cancelled";
            default:
                List<string> parts = [transfer.BytesTotal > 0 ? $"{Bytes(transfer.BytesDone)} of {Bytes(transfer.BytesTotal)}" : Bytes(transfer.BytesDone)];
                if (transfer.FilesTotal > 1)
                {
                    parts.Add($"{transfer.FilesDone} of {transfer.FilesTotal} files");
                }

                if (transfer.BytesPerSecond >= 1)
                {
                    parts.Add($"{Bytes((long)transfer.BytesPerSecond)}/s");
                }

                if (transfer.TimeLeft is { } left)
                {
                    parts.Add(TimeLeft(left));
                }

                return string.Join(" · ", parts);
        }
    }
}
