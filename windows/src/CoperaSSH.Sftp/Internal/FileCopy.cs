using System.IO.Pipelines;
using System.Runtime.ExceptionServices;

namespace CoperaSSH.Sftp;

/// <summary>Copies one file between any two sides, through a bounded buffer in memory.</summary>
internal static class FileCopy
{
    private const int ChunkSize = 64 * 1024;
    private const int BufferSize = 4 * 1024 * 1024;

    /// <param name="source">Reads.</param>
    /// <param name="from">The file there.</param>
    /// <param name="destination">Writes.</param>
    /// <param name="to">The file there.</param>
    /// <param name="permissions">Of the source.</param>
    /// <param name="copied">Called with the size of each piece handed to the destination.</param>
    /// <param name="cancellationToken">Stops both sides.</param>
    internal static async Task RunAsync(
        IFileSystem source, string from, IFileSystem destination, string to, PermissionMode? permissions,
        Action<int> copied, CancellationToken cancellationToken)
    {
        var pipe = new Pipe(new PipeOptions(
            pauseWriterThreshold: BufferSize, resumeWriterThreshold: BufferSize / 2, minimumSegmentSize: ChunkSize,
            useSynchronizationContext: false));
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        var reading = ReadAsync(source, from, pipe.Writer, stop.Token);
        try
        {
            // A failure of the source arrives here too, as an exception of the stream.
            await using var input = new CountingStream(pipe.Reader.AsStream(), copied);
            await destination.WriteAsync(to, input, permissions, new FileOrigin(source, from), stop.Token).ConfigureAwait(false);
        }
        finally
        {
            await stop.CancelAsync().ConfigureAwait(false);
            await reading.ConfigureAwait(false);
        }
    }

    private static async Task ReadAsync(IFileSystem source, string path, PipeWriter writer, CancellationToken cancellationToken)
    {
        try
        {
            await using var output = writer.AsStream(leaveOpen: true);
            await source.ReadAsync(path, output, cancellationToken).ConfigureAwait(false);
            await writer.CompleteAsync().ConfigureAwait(false);
        }
#pragma warning disable CA1031 // Handed to the reader of the pipe, which throws it.
        catch (Exception exception)
#pragma warning restore CA1031
        {
            await writer.CompleteAsync(exception).ConfigureAwait(false);
        }
    }
}

/// <summary>A stream that is only read, from start to end.</summary>
internal abstract class ReadOnlyStream(Stream inner) : Stream
{
    public override bool CanRead => true;

    public override bool CanSeek => false;

    public override bool CanWrite => false;

    public override long Length => throw new NotSupportedException();

    public override long Position
    {
        get => throw new NotSupportedException();
        set => throw new NotSupportedException();
    }

    public abstract override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default);

    public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) =>
        ReadAsync(buffer.AsMemory(offset, count), cancellationToken).AsTask();

    public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();

    public override void Flush()
    {
    }

    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();

    public override void SetLength(long value) => throw new NotSupportedException();

    public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            inner.Dispose();
        }

        base.Dispose(disposing);
    }
}

/// <summary>Tells how much was read.</summary>
internal sealed class CountingStream(Stream inner, Action<int> read) : ReadOnlyStream(inner)
{
    private readonly Stream _inner = inner;

    public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
    {
        var count = await _inner.ReadAsync(buffer, cancellationToken).ConfigureAwait(false);
        if (count > 0)
        {
            read(count);
        }

        return count;
    }
}

/// <summary>
/// What SSH.NET uploads. When reading fails or is cancelled this ends the file early instead of throwing: after an
/// exception SSH.NET leaves the file open on the server, and a Windows server then refuses to delete it.
/// </summary>
internal sealed class UploadSource(Stream inner, CancellationToken stop) : ReadOnlyStream(inner)
{
    private readonly Stream _inner = inner;

    internal bool WasRead { get; private set; }

    internal long Count { get; private set; }

    /// <summary>Why the file is not complete. Throw it after the upload.</summary>
    internal ExceptionDispatchInfo? Failure { get; private set; }

    public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
    {
        WasRead = true;
        if (Failure is not null)
        {
            return 0;
        }

        try
        {
            var count = await _inner.ReadAsync(buffer, stop).ConfigureAwait(false);
            Count += count;
            return count;
        }
#pragma warning disable CA1031 // Kept for the caller.
        catch (Exception exception)
#pragma warning restore CA1031
        {
            Failure = ExceptionDispatchInfo.Capture(exception);
            return 0;
        }
    }
}

/// <summary>Passes everything on and counts it. Leaves the other stream open.</summary>
internal sealed class CountingOutput(Stream inner) : Stream
{
    internal long Count { get; private set; }

    public override bool CanRead => false;

    public override bool CanSeek => false;

    public override bool CanWrite => true;

    public override long Length => throw new NotSupportedException();

    public override long Position
    {
        get => throw new NotSupportedException();
        set => throw new NotSupportedException();
    }

    public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
    {
        await inner.WriteAsync(buffer, cancellationToken).ConfigureAwait(false);
        Count += buffer.Length;
    }

    public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) =>
        WriteAsync(buffer.AsMemory(offset, count), cancellationToken).AsTask();

    public override void Write(byte[] buffer, int offset, int count)
    {
        inner.Write(buffer, offset, count);
        Count += count;
    }

    public override void Flush() => inner.Flush();

    public override Task FlushAsync(CancellationToken cancellationToken) => inner.FlushAsync(cancellationToken);

    public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();

    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();

    public override void SetLength(long value) => throw new NotSupportedException();
}
