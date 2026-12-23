namespace CoperaSSH.Sftp;

public sealed partial class TransferManager
{
    private async Task RunAsync(Job job)
    {
        TransferState state;
        FileException? failure = null;
        try
        {
            state = await CopyItemAsync(job).ConfigureAwait(false) ? TransferState.Completed : TransferState.Skipped;
        }
        catch (OperationCanceledException)
        {
            state = TransferState.Cancelled;
        }
#pragma warning disable CA1031 // Whatever went wrong belongs to this transfer; the others go on.
        catch (Exception exception)
#pragma warning restore CA1031
        {
            state = job.Token.IsCancellationRequested ? TransferState.Cancelled : TransferState.Failed;
            failure = exception as FileException ?? new FileException(FileError.Other, exception.Message, exception);
        }

        Update(job, progress => Measured(job, progress) with
        {
            State = state,
            Failure = state == TransferState.Failed ? failure : null,
            CurrentFile = null,
            TimeLeft = null,
        });
    }

    /// <summary>False when the user chose to skip it.</summary>
    private async Task<bool> CopyItemAsync(Job job)
    {
        var request = job.Progress.Request;
        var source = await request.Source.FindAsync(request.SourcePath, followLink: true, job.Token).ConfigureAwait(false)
            ?? throw new FileException(FileError.NotFound, $"{job.Progress.Name} no longer exists");
        source = source with { Name = job.Progress.Name, Path = request.SourcePath };
        if (source.Kind is not (FileKind.Directory or FileKind.File))
        {
            throw new FileException(FileError.Other, $"{source.Name} is not a file or a folder");
        }

        if (await ChooseDestinationAsync(job, source).ConfigureAwait(false) is not var (destination, replaced))
        {
            return false;
        }

        if (source.Kind == FileKind.File)
        {
            Update(job, progress => progress with { FilesTotal = 1, BytesTotal = source.Size });
        }

        await ReplaceAsync(request.Destination, destination, replaced, path => source.Kind == FileKind.Directory
            ? CopyDirectoryAsync(job, source, path)
            : CopyFileAsync(job, source, path, source.Name), job.Token).ConfigureAwait(false);
        return true;
    }

    /// <summary>
    /// Where the item goes, after names Windows refuses and conflicts, and what of another kind must make way for it.
    /// <c>null</c> to skip it.
    /// </summary>
    private async Task<(string Path, FileEntry? Replaced)?> ChooseDestinationAsync(Job job, FileEntry source)
    {
        var (from, to, directory) = (job.Progress.Request.Source, job.Progress.Request.Destination, job.Progress.Request.DestinationDirectory);
        var sameSide = from.IsSameAs(to);
        if (sameSide && source.Kind == FileKind.Directory && IsWithin(to, directory, source.Path))
        {
            throw new FileException(FileError.Other, $"{source.Name} cannot be copied into itself");
        }

        await _choosing.WaitAsync(job.Token).ConfigureAwait(false);
        try
        {
            var name = to.MakeSafeName(source.Name);
            var path = to.Join(directory, name);
            FileEntry? replaced = null;
            var isItself = sameSide && to.NameComparer.Equals(path, source.Path);
            var existing = isItself ? source : await to.FindAsync(path, followLink: false, job.Token).ConfigureAwait(false);
            if (IsReserved(job, path) || isItself)
            {
                // Next to itself, or next to a transfer that has not written it yet: a second copy, never a question.
                name = await UniqueNameAsync(job, name).ConfigureAwait(false);
            }
            else if (existing is not null)
            {
                switch (await ResolveAsync(new TransferConflict(
                    job.Progress.Id, job.Progress.Request.Direction, source, existing), to, job.Token).ConfigureAwait(false))
                {
                    case ConflictResolution.Skip:
                        return null;
                    case ConflictResolution.KeepBoth:
                        name = await UniqueNameAsync(job, name).ConfigureAwait(false);
                        break;
                    case ConflictResolution.Overwrite:
                        // A folder merges into a folder and a file replaces a file. Anything else makes way, and so does
                        // a link, or the copy would be written to where it leads.
                        replaced = existing.Kind == source.Kind ? null : existing;
                        break;
                    default:
                        throw new OperationCanceledException();
                }
            }

            var destination = to.Join(directory, name);
            Update(job, progress => progress with
            {
                DestinationPath = destination,
                Notes = to.MakeSafeName(source.Name) == source.Name
                    ? progress.Notes
                    : progress.Notes with { Renamed = [new RenamedItem(source.Name, name)] },
            });
            return (destination, replaced);
        }
        finally
        {
            _choosing.Release();
        }
    }

    private async Task<ConflictResolution> ResolveAsync(TransferConflict conflict, IFileSystem to, CancellationToken cancellationToken)
    {
        // An answer about a file must not remove a folder.
        var isSameKind = conflict.Existing.Kind == conflict.Source.Kind;
        var answer = isSameKind ? _answerForAll : null;
        if (answer is { Resolution: not ConflictResolution.Overwrite })
        {
            return answer.Value.Resolution;
        }

        // Another kind of item stays until the copy is complete.
        conflict = conflict with
        {
            StoppingLosesExisting = isSameKind && !await to.KeepsOldFileAsync(conflict.Existing, cancellationToken).ConfigureAwait(false),
            MayLeadElsewhere = isSameKind && conflict.Existing.Kind == FileKind.Directory && to.MayHideLinks,
        };
        if (answer is { } overwrite && overwrite.Question.WarnsOfAll(conflict))
        {
            return overwrite.Resolution;
        }

        if (_askConflict is null)
        {
            throw new FileException(FileError.AlreadyExists, $"{conflict.Existing.Name} already exists");
        }

        var decision = await _askConflict(conflict, cancellationToken).ConfigureAwait(false);
        if (isSameKind)
        {
            _answerForAll = decision.ApplyToAll ? (decision.Resolution, conflict) : null;
        }

        return decision.Resolution;
    }

    private Task<string> UniqueNameAsync(Job job, string name)
    {
        var request = job.Progress.Request;
        return FileNames.MakeUniqueAsync(name, async candidate =>
        {
            var path = request.Destination.Join(request.DestinationDirectory, candidate);
            return IsReserved(job, path)
                || await request.Destination.FindAsync(path, followLink: false, job.Token).ConfigureAwait(false) is not null;
        });
    }

    /// <summary>Another running transfer writes there.</summary>
    private bool IsReserved(Job job, string path)
    {
        var destination = job.Progress.Request.Destination;
        lock (_lock)
        {
            return _jobs.Exists(other => other != job && other.Progress.State == TransferState.Running
                && other.Progress.Request.Destination.IsSameAs(destination)
                && destination.NameComparer.Equals(other.Progress.DestinationPath, path));
        }
    }

    private static bool IsWithin(IFileSystem side, string path, string directory)
    {
        for (var current = path; ;)
        {
            if (side.NameComparer.Equals(current, directory))
            {
                return true;
            }

            var parent = side.GetParent(current);
            if (parent == current)
            {
                return false;
            }

            current = parent;
        }
    }

    private async Task CopyFileAsync(Job job, FileEntry source, string destination, string displayPath)
    {
        var request = job.Progress.Request;
        Update(job, progress => progress with { CurrentFile = displayPath });
        await FileCopy.RunAsync(
            request.Source, source.Path, request.Destination, destination, source.Permissions,
            count =>
            {
                if (job.Meter.Add(count, _options.ProgressInterval))
                {
                    Update(job, progress => Measured(job, progress));
                }
            },
            job.Token).ConfigureAwait(false);
        await CopyAttributesAsync(request.Destination, destination, source, job.Token).ConfigureAwait(false);
        Update(job, progress => Measured(job, progress) with { FilesDone = progress.FilesDone + 1 });
    }

    /// <summary>Best effort: some servers and file systems refuse times or permissions, and the contents are what matters.</summary>
    private static async Task CopyAttributesAsync(
        IFileSystem side, string path, FileEntry source, CancellationToken cancellationToken)
    {
        try
        {
            await side.CopyAttributesAsync(path, source, cancellationToken).ConfigureAwait(false);
        }
        catch (FileException exception) when (exception.Error != FileError.ConnectionLost)
        {
        }
    }

    private async Task CopyDirectoryAsync(Job job, FileEntry root, string destination)
    {
        var request = job.Progress.Request;
        var tree = await TransferTree.ScanAsync(request.Source, root, destination, request.Destination, job.Token).ConfigureAwait(false);
        Update(job, progress => progress with
        {
            FilesTotal = tree.Files.Count,
            BytesTotal = tree.Files.Sum(file => file.Source.Size),
            Notes = new TransferNotes(tree.SkippedLinks, [.. progress.Notes.Renamed, .. tree.Renamed]) { SkippedOthers = tree.SkippedOthers },
        });
        HashSet<string> merged = new(request.Destination.NameComparer);
        foreach (var directory in tree.Directories)
        {
            var existing = await request.Destination.FindAsync(directory.Destination, followLink: false, job.Token).ConfigureAwait(false);
            if (existing is null)
            {
                await request.Destination.CreateDirectoryAsync(directory.Destination, job.Token).ConfigureAwait(false);
            }
            else if (existing.Kind != FileKind.Directory)
            {
                // Also a link to a folder: following it would write outside the folder the user chose.
                throw new FileException(FileError.AlreadyExists, $"{existing.Path} already exists and is not a folder");
            }
            else
            {
                merged.Add(directory.Destination);
            }
        }

        foreach (var file in tree.Files)
        {
            // A file must replace a link of its name, not be written to where the link leads. Whether two names are one, the server knows.
            var inTheWay = merged.Contains(request.Destination.GetParent(file.Destination))
                && await request.Destination.FindAsync(file.Destination, followLink: false, job.Token).ConfigureAwait(false)
                    is { Kind: FileKind.Link } link ? link : null;
            await ReplaceAsync(
                request.Destination, file.Destination, inTheWay,
                path => CopyFileAsync(job, file.Source, path, file.RelativePath), job.Token).ConfigureAwait(false);
        }

        // Last and deepest first: writing into a folder changes its time, and a read-only one could not be filled.
        foreach (var directory in tree.Directories.Reverse())
        {
            await CopyAttributesAsync(request.Destination, directory.Destination, directory.Source, job.Token).ConfigureAwait(false);
        }
    }

    private static TransferProgress Measured(Job job, TransferProgress progress)
    {
        var (bytes, rate) = job.Meter.Reading;
        return progress with
        {
            BytesDone = bytes,
            BytesPerSecond = rate,
            TimeLeft = rate > 0 && progress.BytesTotal > bytes ? TimeSpan.FromSeconds((progress.BytesTotal - bytes) / rate) : null,
        };
    }
}
