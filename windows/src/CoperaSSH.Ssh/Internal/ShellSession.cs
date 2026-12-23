using System.Buffers.Binary;
using System.Runtime.CompilerServices;
using System.Text;
using System.Threading.Channels;
using Renci.SshNet;

namespace CoperaSSH.Ssh;

/// <summary>A shell on its own connection.</summary>
internal sealed class ShellSession(ConnectionRequest request, IKnownHostsStore knownHosts)
    : SshConnection(request, knownHosts), ISshSession
{
    private const int ChunkSize = 64 * 1024;

    private readonly Channel<byte[]> _output = Channel.CreateBounded<byte[]>(new BoundedChannelOptions(4) { SingleReader = true });
    private readonly Channel<Action<ShellStream>> _input =
        Channel.CreateUnbounded<Action<ShellStream>>(new UnboundedChannelOptions { SingleReader = true });

    private readonly Lock _sizeLock = new();
    private TerminalSize _size = request.Terminal;
    private bool _open;
    private bool _reading;

    public async IAsyncEnumerable<ReadOnlyMemory<byte>> ReadOutputAsync(
        [EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        await foreach (var chunk in _output.Reader.ReadAllAsync(cancellationToken).ConfigureAwait(false))
        {
            yield return chunk;
        }
    }

    public void Write(ReadOnlySpan<byte> data)
    {
        if (data.Length > 0 && Stage is SessionStage.Ready)
        {
            var copy = data.ToArray();
            _input.Writer.TryWrite(stream => Send(stream, copy));
        }
    }

    public void Resize(int columns, int rows)
    {
        if (columns < 1 || rows < 1)
        {
            return;
        }

        lock (_sizeLock)
        {
            _size = new TerminalSize(columns, rows);
            if (_open)
            {
                _input.Writer.TryWrite(stream => stream.ChangeWindowSize((uint)columns, (uint)rows, 0, 0));
            }
        }
    }

    protected override BaseClient CreateClient(ConnectionInfo info) => new SshClient(info);

    protected override async Task<SessionStage> ServeAsync(Link link)
    {
        int? exitCode = null;
        var closed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        // SSH.NET drops the exit status of a shell. The connection has one channel, so these messages are the shell's.
        link.Session.ChannelRequestReceived += (_, e) =>
        {
            if (e.Message.RequestName == "exit-status" && e.Message.RequestData.Length >= 5)
            {
                exitCode = (int)BinaryPrimitives.ReadUInt32BigEndian(e.Message.RequestData.AsSpan(1));
            }
        };

        using var gate = new OutputGate();
        link.IsPaused = () => gate.IsClosed;
        var stream = OpenStream(link, gate);
        stream.Closed += (_, _) => closed.TrySetResult();
        if (!stream.CanWrite)
        {
            closed.TrySetResult(); // it ended before the line above
        }

        using var stop = CancellationTokenSource.CreateLinkedTokenSource(Disconnecting);
        var writing = Task.Run(() => WriteAsync(stream, stop.Token), CancellationToken.None);
        _reading = true;
        new Thread(() => ReadOutput(stream, gate)) { IsBackground = true, Name = "SSH output" }.Start();
        Report(new SessionStage.Ready());

        await Task.WhenAny(closed.Task, link.Ended, Task.Delay(Timeout.Infinite, Disconnecting)).ConfigureAwait(false);
        var final = Disconnecting.IsCancellationRequested ? new SessionStage.Closed(null)
            : closed.Task.IsCompleted || exitCode is not null ? new SessionStage.Closed(exitCode)
            : await EndOfAsync(link).ConfigureAwait(false);

        // The order matters. SSH.NET's stream and channel lock each other in opposite orders when this side and the
        // receive thread close them at the same time, so the connection (and with it that thread) ends first.
        gate.Release();
        await stop.CancelAsync().ConfigureAwait(false);
        if (await link.CloseAsync().ConfigureAwait(false))
        {
            // A dropped connection leaves the stream's reader blocked for ever. What the stream holds stays readable.
            await stream.DisposeAsync().ConfigureAwait(false);
            await writing.ConfigureAwait(false);
        }
        else
        {
            _output.Writer.TryComplete();
        }

        return final;
    }

    protected override void OnEnded()
    {
        if (!_reading)
        {
            _output.Writer.TryComplete(); // no shell opened, so no thread will do it
        }
    }

    private static void Send(ShellStream stream, byte[] data)
    {
        stream.Write(data);
        stream.Flush();
    }

    private ShellStream OpenStream(Link link, OutputGate gate)
    {
        lock (_sizeLock)
        {
            var stream = ((SshClient)link.Client).CreateShellStream(
                ConnectionRequest.TerminalType, (uint)_size.Columns, (uint)_size.Rows, 0, 0, ChunkSize);
            stream.DataReceived += (_, e) => gate.Add(e.Data.Length);
            _open = true;
            return stream;
        }
    }

    /// <summary>Input goes out in order from here: a full window or a dead link must not block the caller.</summary>
    private async Task WriteAsync(ShellStream stream, CancellationToken cancellationToken)
    {
        try
        {
            await foreach (var send in _input.Reader.ReadAllAsync(cancellationToken).ConfigureAwait(false))
            {
                send(stream);
            }
        }
#pragma warning disable CA1031 // The stream or the connection ended; the stage says why.
        catch (Exception)
#pragma warning restore CA1031
        {
            _input.Writer.TryComplete();
        }
    }

    /// <summary>Runs on its own thread, as reads block. Ends when the stream is closed and empty, or the user disconnects.</summary>
    private void ReadOutput(ShellStream stream, OutputGate gate)
    {
        try
        {
            var buffer = new byte[ChunkSize];
            var startup = Request.StartupCommand;
            while (stream.Read(buffer) is var count && count > 0)
            {
                gate.Remove(count);
                _output.Writer.WriteAsync(buffer.AsSpan(0, count).ToArray(), Disconnecting).AsTask().GetAwaiter().GetResult();
                if (startup is not null)
                {
                    var command = Encoding.UTF8.GetBytes(startup + "\r");
                    startup = null;
                    _input.Writer.TryWrite(target => Send(target, command));
                }
            }
        }
        catch (Exception exception) when (exception is OperationCanceledException or ChannelClosedException)
        {
            // The session is over; nobody reads the rest.
        }
        finally
        {
            _output.Writer.TryComplete();
        }
    }
}

/// <summary>
/// Stops the receive thread while too much output waits for the reader. SSH.NET keeps acknowledging what it receives, so
/// without this a fast server fills the memory; with it, TCP slows the server down.
/// </summary>
internal sealed class OutputGate : IDisposable
{
    internal const long HighWater = 4 * 1024 * 1024;
    internal const long LowWater = 1024 * 1024;

    private readonly ManualResetEventSlim _open = new(initialState: true);
    private long _waiting;
    private volatile bool _released;

    internal bool IsClosed => !_open.IsSet;

    /// <summary>Counts received bytes, and blocks while there are too many.</summary>
    internal void Add(int count)
    {
        if (Interlocked.Add(ref _waiting, count) > HighWater && !_released)
        {
            _open.Reset();
            if (_released || Interlocked.Read(ref _waiting) < LowWater)
            {
                _open.Set(); // the reader caught up, or the shell ended, between the two lines above
            }

            _open.Wait();
        }
    }

    internal void Remove(int count)
    {
        if (Interlocked.Add(ref _waiting, -count) < LowWater)
        {
            _open.Set();
        }
    }

    internal void Release()
    {
        _released = true;
        _open.Set();
    }

    /// <summary>The event has no unmanaged part unless its wait handle is used; late callers may still touch it.</summary>
    public void Dispose() => Release();
}
