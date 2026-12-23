using CoperaSSH.Sftp;

namespace CoperaSSH.Desktop;

/// <summary>"Already exists", with what is on both sides.</summary>
public sealed record ConflictQuestion(string Title, string Message, string SourceLabel, string SourceDetail, string ExistingDetail)
{
    /// <summary>What an overwrite risks, shown before the choice.</summary>
    public string? Warning { get; init; }

    /// <summary>
    /// False between a file and a folder, or a link: overwriting deletes what is there, so the answer is for this one only.
    /// </summary>
    public bool CanApplyToAll { get; init; } = true;

    /// <summary>What is chosen when the question opens.</summary>
    public ConflictResolution Suggested => CanApplyToAll ? ConflictResolution.KeepBoth : ConflictResolution.Skip;

    internal static ConflictQuestion For(TransferConflict conflict)
    {
        var (source, existing) = (conflict.Source, conflict.Existing);
        var place = conflict.Direction is TransferDirection.Upload or TransferDirection.RemoteCopy ? "on the server" : "on this PC";
        var isSameKind = IsSameKind(conflict);
        return new ConflictQuestion(
            $"“{existing.Name}” already exists",
            (isSameKind, existing.Kind) switch
            {
                (true, FileKind.Directory) => $"A folder with this name is already {place}. Overwrite merges the two folders.",
                (true, _) => $"A file with this name is already {place}. Overwrite replaces it.",
                (_, FileKind.Directory) => $"“{existing.Name}” is a folder {place}, and you are copying a file.",
                (_, FileKind.Link) => $"“{existing.Name}” is a link {place}. Overwrite replaces the link; what it leads to stays.",
                _ => $"“{existing.Name}” is a file {place}, and you are copying a folder. Overwrite deletes the file.",
            },
            conflict.Direction is TransferDirection.Upload or TransferDirection.LocalCopy ? "From this PC" : "From the server",
            Detail(source), Detail(existing))
        {
            CanApplyToAll = isSameKind,
            Warning = Warn(conflict),
        };
    }

    private static string? Warn(TransferConflict conflict)
    {
        var existing = conflict.Existing;
        if (existing.Kind == FileKind.Directory && !IsSameKind(conflict))
        {
            return $"Overwrite deletes the folder “{existing.Name}” and everything in it.";
        }

        List<string> warnings = [];
        if (conflict.MayLeadElsewhere)
        {
            warnings.Add("Folders on this server may be links to other places. Files are written where they lead.");
        }

        if (conflict.StoppingLosesExisting)
        {
            warnings.Add(existing.Kind == FileKind.Directory
                ? "If you overwrite and then cancel or lose the connection, the file being replaced at that moment is lost."
                : "If you overwrite and then cancel or lose the connection, the old one is lost.");
        }

        return warnings.Count == 0 ? null : string.Join(" ", warnings);
    }

    internal static bool IsSameKind(TransferConflict conflict) => conflict.Source.Kind == conflict.Existing.Kind;

    private static string Detail(FileEntry entry) => entry.Kind == FileKind.Link
        ? $"{FileText.Kind(entry)} · {FileText.Date(entry.Modified)}"
        : $"{(entry.IsNavigable ? "Folder" : FileText.Bytes(entry.Size))} · {FileText.Date(entry.Modified)}";
}
