using CoperaSSH.Ssh;
using CoperaSSH.Ssh.Tests.Live;

namespace CoperaSSH.Sftp.Tests.Live;

/// <summary>The servers run on this machine, so a test can look at their files directly.</summary>
public abstract class SftpLiveTestBase : IDisposable
{
    private readonly SshTransport _transport = new(new InMemoryKnownHostsStore());

    protected SftpLiveTestBase() => Local = new LocalFileSystem(Here.Path, windowsNames: true);

    private protected TempFolder Remote { get; } = new();

    private protected TempFolder Here { get; } = new();

    private protected LocalFileSystem Local { get; }

    public void Dispose()
    {
        _transport.DisposeAsync().AsTask().Wait(TimeSpan.FromSeconds(10));
        Remote.Dispose();
        Here.Dispose();
        GC.SuppressFinalize(this);
    }

    /// <summary>The path as the server writes it: Windows' OpenSSH says <c>/C:/Users/x</c>.</summary>
    private protected string At(string relativePath = "")
    {
        var path = relativePath.Length == 0 ? Remote.Path : Remote[relativePath];
        return OperatingSystem.IsWindows() ? "/" + path.Replace('\\', '/') : path;
    }

    private protected static async Task<TransferProgress> CompleteAsync(TransferManager transfers, TransferRequest request)
    {
        var result = (await transfers.WaitAsync(transfers.Enqueue(request)).WaitAsync(TimeSpan.FromSeconds(60)))!;
        Assert.True(result.State == TransferState.Completed, $"{result.State}: {result.Failure}");
        return result;
    }

    private protected async Task<RemoteFileSystem> OpenAsync(ConnectionRequest? request = null)
    {
        var connection = _transport.OpenSftp(request ?? LiveServers.Real());
        var stage = await connection.WaitUntilReadyAsync().WaitAsync(TimeSpan.FromSeconds(20));
        Assert.True(stage is SessionStage.Ready, stage.ToString());
        return RemoteFileSystem.Open(connection);
    }
}
