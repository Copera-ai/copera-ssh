using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.Sftp;

namespace CoperaSSH.App.Sftp;

/// <summary>Widths of the columns after the name; 0 hides one in a narrow pane.</summary>
internal sealed record FileColumns(double Date, double Size, double Kind)
{
    private const double KindFrom = 540;
    private const double DateFrom = 400;

    public static FileColumns For(double width) => new(width >= DateFrom ? 150 : 0, 84, width >= KindFrom ? 104 : 0);
}

/// <summary>An entry on screen. A change of anything raises a change of every property.</summary>
/// <param name="entry">What it shows.</param>
/// <param name="columns">The widths.</param>
/// <param name="endRename">Takes the edited name, or <c>null</c> to keep the old one.</param>
internal sealed class FileRow(FileEntry entry, FileColumns columns, Action<string?> endRename) : ObservableObject
{
    public FileEntry Entry { get; private set; } = entry;

    public FileColumns Columns { get; private set; } = columns;

    /// <summary>The part of the name to mark.</summary>
    public string Filter { get; private set; } = "";

    public bool IsRenaming { get; private set; }

    public Action<string?> EndRename { get; } = endRename;

    public bool IsDropTarget
    {
        get;
        set
        {
            if (field != value)
            {
                field = value;
                RaisePropertyChanged("");
            }
        }
    }

    public void Update(FileEntry newEntry, FileColumns newColumns, string filter, bool isRenaming)
    {
        if ((Entry, Columns, Filter, IsRenaming) != (newEntry, newColumns, filter, isRenaming))
        {
            (Entry, Columns, Filter, IsRenaming) = (newEntry, newColumns, filter, isRenaming);
            RaisePropertyChanged("");
        }
    }

    public override string ToString() => FileText.Describe(Entry);

    public static string GlyphOf(FileEntry entry) => entry switch
    {
        { IsNavigable: true } => Glyphs.Folder,
        { Kind: FileKind.Link } => Glyphs.Link,
        { Kind: FileKind.Other } => Glyphs.Unknown,
        _ => FileText.Extension(entry.Name).ToUpperInvariant() switch
        {
            "PNG" or "JPG" or "JPEG" or "GIF" or "HEIC" or "WEBP" or "TIFF" or "BMP" or "SVG" => Glyphs.Picture,
            "ZIP" or "GZ" or "TGZ" or "BZ2" or "XZ" or "TAR" or "7Z" or "RAR" or "ZST" => Glyphs.Archive,
            "SH" or "PS1" or "PY" or "RB" or "JS" or "TS" or "GO" or "RS" or "C" or "H" or "CS" or "JSON" or "YML" or "YAML" or "TOML" => Glyphs.Code,
            _ => Glyphs.Document,
        },
    };
}
