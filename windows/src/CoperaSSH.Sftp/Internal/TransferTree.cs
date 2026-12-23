using CoperaSSH.Core;

namespace CoperaSSH.Sftp;

/// <summary>A directory to copy: what is in it, and where each part goes.</summary>
internal sealed record TransferTree(
    IReadOnlyList<TransferTree.Item> Directories, IReadOnlyList<TransferTree.Item> Files,
    ValueList<string> SkippedLinks, ValueList<string> SkippedOthers, ValueList<RenamedItem> Renamed)
{
    /// <summary>
    /// Directories come before what they hold. Links inside are listed and not followed, so there are no loops and nothing
    /// from outside the directory. Names from a server can be invalid on Windows, or two can differ only in case: each
    /// part gets a name that is valid and unique among its siblings.
    /// </summary>
    internal static async Task<TransferTree> ScanAsync(
        IFileSystem source, FileEntry root, string destination, IFileSystem target, CancellationToken cancellationToken)
    {
        List<Item> directories = [new(root, destination, "")];
        List<Item> files = [];
        List<string> links = [];
        List<string> others = [];
        List<RenamedItem> renamed = [];
        for (var next = 0; next < directories.Count; next++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var parent = directories[next];
            var taken = new HashSet<string>(target.NameComparer);
            var children = await source.ListAsync(parent.Source.Path, cancellationToken).ConfigureAwait(false);

            // Names that are fine as they are go first, so a repaired one never takes theirs.
            foreach (var child in children.OrderBy(child => target.MakeSafeName(child.Name) != child.Name)
                .ThenBy(child => child.Name, StringComparer.Ordinal))
            {
                var relativePath = parent.RelativePath.Length == 0 ? child.Name : $"{parent.RelativePath}/{child.Name}";
                if (child.Kind is not (FileKind.Directory or FileKind.File))
                {
                    (child.Kind == FileKind.Link ? links : others).Add(relativePath);
                    continue;
                }

                var name = target.MakeSafeName(child.Name);
                if (!taken.Add(name))
                {
                    name = await FileNames.MakeUniqueAsync(name, candidate => Task.FromResult(!taken.Add(candidate))).ConfigureAwait(false);
                }

                if (name != child.Name)
                {
                    renamed.Add(new RenamedItem(relativePath, name));
                }

                (child.Kind == FileKind.Directory ? directories : files)
                    .Add(new Item(child, target.Join(parent.Destination, name), relativePath));
            }
        }

        return new TransferTree(directories, files, [.. links], [.. others], [.. renamed]);
    }

    /// <param name="Source">What to copy.</param>
    /// <param name="Destination">Its path on the other side.</param>
    /// <param name="RelativePath">For display: below the root, with the source's names.</param>
    internal sealed record Item(FileEntry Source, string Destination, string RelativePath);
}
