using System.Globalization;

namespace CoperaSSH.Sftp;

public enum BrowserSortKey
{
    Name,
    Date,
    Size,
    Kind,
}

/// <summary>The order of a pane. Folders, and links to folders, always come first.</summary>
public sealed record BrowserSort(BrowserSortKey Key = BrowserSortKey.Name, bool Ascending = true) : IComparer<FileEntry>
{
    /// <summary>As people read: without case, and <c>file2</c> before <c>file10</c>.</summary>
    private static readonly StringComparer Names =
        StringComparer.Create(CultureInfo.CurrentCulture, CompareOptions.IgnoreCase | CompareOptions.NumericOrdering);

    public int Compare(FileEntry? x, FileEntry? y)
    {
        if (x is null || y is null)
        {
            return (x is null ? 0 : 1) - (y is null ? 0 : 1);
        }

        if (x.IsNavigable != y.IsNavigable)
        {
            return x.IsNavigable ? -1 : 1;
        }

        var order = Key switch
        {
            BrowserSortKey.Date => Nullable.Compare(x.Modified, y.Modified),
            BrowserSortKey.Size => x.Size.CompareTo(y.Size),
            BrowserSortKey.Kind => string.CompareOrdinal(KindLabel(x), KindLabel(y)),
            _ => Names.Compare(x.Name, y.Name),
        };
        if (order != 0)
        {
            return Ascending ? order : -order;
        }

        var byName = Names.Compare(x.Name, y.Name);
        return byName != 0 ? byName : string.CompareOrdinal(x.Path, y.Path);
    }

    private static string KindLabel(FileEntry entry) =>
        $"{entry.Kind}:{FileNames.Split(entry.Name).Extension.ToUpperInvariant()}";
}
