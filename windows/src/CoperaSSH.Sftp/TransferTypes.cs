namespace CoperaSSH.Sftp;

public enum TransferDirection
{
    Upload,
    Download,

    /// <summary>Server to server, the same or another, streamed through this PC without a temporary file.</summary>
    RemoteCopy,
    LocalCopy,
}

/// <summary>One item to copy: a file, or a directory with everything in it.</summary>
public sealed record TransferRequest(IFileSystem Source, string SourcePath, IFileSystem Destination, string DestinationDirectory)
{
    public TransferDirection Direction => (Source.IsRemote, Destination.IsRemote) switch
    {
        (false, true) => TransferDirection.Upload,
        (true, false) => TransferDirection.Download,
        (true, true) => TransferDirection.RemoteCopy,
        (false, false) => TransferDirection.LocalCopy,
    };
}

public enum TransferState
{
    Queued,
    Running,
    Completed,
    Cancelled,

    /// <summary>Something was there already and the answer was to skip.</summary>
    Skipped,
    Failed,
}

/// <summary>A snapshot of one transfer.</summary>
public sealed record TransferProgress
{
    public Guid Id { get; init; } = Guid.NewGuid();

    public required TransferRequest Request { get; init; }

    /// <summary>The source's own name.</summary>
    public required string Name { get; init; }

    /// <summary>Where the item lands. Differs from the request after "keep both" and for names Windows does not allow.</summary>
    public required string DestinationPath { get; init; }

    public TransferState State { get; init; }

    /// <summary>Set when the state is <see cref="TransferState.Failed"/>.</summary>
    public FileException? Failure { get; init; }

    public long BytesDone { get; init; }

    /// <summary>0 until a directory has been scanned.</summary>
    public long BytesTotal { get; init; }

    public int FilesDone { get; init; }

    public int FilesTotal { get; init; }

    /// <summary>The file being copied, relative to the item.</summary>
    public string? CurrentFile { get; init; }

    /// <summary>Smoothed.</summary>
    public double BytesPerSecond { get; init; }

    /// <summary><c>null</c> while unknown.</summary>
    public TimeSpan? TimeLeft { get; init; }

    public TransferNotes Notes { get; init; } = TransferNotes.None;

    public bool IsFinished => State is not (TransferState.Queued or TransferState.Running);

    /// <summary>0 to 1.</summary>
    public double Fraction =>
        State == TransferState.Completed ? 1 : BytesTotal > 0 ? Math.Min(1, (double)BytesDone / BytesTotal) : 0;
}

/// <summary>The destination is taken.</summary>
public sealed record TransferConflict(Guid TransferId, TransferDirection Direction, FileEntry Source, FileEntry Existing)
{
    /// <summary>
    /// After <see cref="ConflictResolution.Overwrite"/> this file, or files in this folder, are written over directly, so stopping
    /// the transfer or losing the connection loses them. Tell the user before they choose.
    /// </summary>
    public bool StoppingLosesExisting { get; init; }

    /// <summary>
    /// Two folders become one where <see cref="IFileSystem.MayHideLinks"/>: files may be written to where a link leads. Tell the user
    /// before they choose.
    /// </summary>
    public bool MayLeadElsewhere { get; init; }

    /// <summary>Whether an answer to this question was given knowing what the other one risks.</summary>
    public bool WarnsOfAll(TransferConflict other)
    {
        ArgumentNullException.ThrowIfNull(other);
        return (StoppingLosesExisting || !other.StoppingLosesExisting) && (MayLeadElsewhere || !other.MayLeadElsewhere);
    }
}

public enum ConflictResolution
{
    /// <summary>Stop this transfer.</summary>
    Cancel,
    Skip,

    /// <summary>Copy under a new name: <c>name 2.ext</c>.</summary>
    KeepBoth,

    /// <summary>Replace a file; merge into an existing directory.</summary>
    Overwrite,
}

/// <param name="Resolution">The answer.</param>
/// <param name="ApplyToAll">
/// Use it for every later conflict of the queue, except between a file and a folder: those are always asked, as an answer about a
/// file must not remove a folder.
/// </param>
public sealed record ConflictDecision(ConflictResolution Resolution, bool ApplyToAll = false);

/// <summary>Asks the user. One question at a time, on a background thread.</summary>
public delegate Task<ConflictDecision> ConflictHandler(TransferConflict conflict, CancellationToken cancellationToken);

public sealed record TransferOptions
{
    /// <summary>Items copied at the same time.</summary>
    public int MaxConcurrent { get; init; } = 2;

    /// <summary>Between two snapshots of one transfer.</summary>
    public TimeSpan ProgressInterval { get; init; } = TimeSpan.FromMilliseconds(100);
}
