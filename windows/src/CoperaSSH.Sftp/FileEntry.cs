using CoperaSSH.Core;

namespace CoperaSSH.Sftp;

public enum FileKind
{
    Directory,
    File,

    /// <summary>A symbolic link, or a junction on Windows.</summary>
    Link,

    /// <summary>Devices, sockets and pipes. Never copied.</summary>
    Other,
}

/// <summary>One row of either pane.</summary>
public sealed record FileEntry
{
    public required string Name { get; init; }

    /// <summary>Absolute, in the form of its side: <c>/home/x</c> or <c>C:\Users\x</c>.</summary>
    public required string Path { get; init; }

    public required FileKind Kind { get; init; }

    public long Size { get; init; }

    public DateTimeOffset? Modified { get; init; }

    /// <summary><c>null</c> on a side without POSIX permissions (Windows).</summary>
    public PermissionMode? Permissions { get; init; }

    public int? UserId { get; init; }

    public int? GroupId { get; init; }

    /// <summary>Where a link leads.</summary>
    public string? LinkTarget { get; init; }

    /// <summary>For a link: it leads to a directory, so opening it navigates.</summary>
    public bool TargetIsDirectory { get; init; }

    /// <summary>A dot file, or one with the Hidden attribute on Windows.</summary>
    public bool IsHidden { get; init; }

    public bool IsNavigable => Kind == FileKind.Directory || (Kind == FileKind.Link && TargetIsDirectory);

    /// <summary>As <c>ls -l</c> prints it, such as <c>drwxr-xr-x</c>. Empty without POSIX permissions.</summary>
    public string PermissionsText => Permissions is not { } mode ? "" : Kind switch
    {
        FileKind.Directory => "d",
        FileKind.Link => "l",
        _ => "-",
    } + mode.Symbolic;
}

public enum FileError
{
    NotFound,
    AccessDenied,
    AlreadyExists,
    InvalidName,

    /// <summary>The SFTP connection is gone. Only connecting again helps.</summary>
    ConnectionLost,
    Other,
}

/// <summary>Every failure of this library. The message is fit for the user.</summary>
public sealed class FileException : Exception
{
    public FileException(FileError error, string message, Exception? inner = null)
        : base(message, inner) => Error = error;

    public FileError Error { get; }
}

/// <summary>One clickable part of the path bar.</summary>
public sealed record Breadcrumb(string Name, string Path);

/// <summary>What one name became because Windows does not allow it, or because two names collide there.</summary>
public sealed record RenamedItem(string Original, string NewName);

/// <summary>The files and folders of <see cref="TransferProgress"/> that were not copied as they are.</summary>
public sealed record TransferNotes(ValueList<string> SkippedLinks, ValueList<RenamedItem> Renamed)
{
    public static TransferNotes None { get; } = new([], []);

    /// <summary>Devices, sockets and pipes, and what the server does not tell the type of.</summary>
    public ValueList<string> SkippedOthers { get; init; } = [];

    public bool IsEmpty => SkippedLinks.Count == 0 && SkippedOthers.Count == 0 && Renamed.Count == 0;
}
