using System.Net;
using System.Net.Sockets;
using CoperaSSH.Ssh.Tests.Live;

namespace CoperaSSH.Ssh.Tests;

/// <summary>Takes the place of <c>test_servers.py</c> when that is not running, with the ports the tests need.</summary>
public sealed class ScriptedServers : IDisposable
{
    private readonly List<IDisposable> _servers = [];

    public ScriptedServers()
    {
        if (!LiveServers.IsAvailable || IsTaken(LiveServers.Modern))
        {
            return;
        }

        _servers.Add(new ScriptedServer(LiveServers.Modern));
        _servers.Add(new ScriptedServer(LiveServers.OtherHostKey));
        _servers.Add(new ScriptedServer(LiveServers.LegacyOnly, legacy: true));
        Listen(LiveServers.Silent, client => Task.Delay(Timeout.Infinite));
        Listen(LiveServers.Freezable, ForwardAsync);
    }

    public void Dispose() => _servers.ForEach(server => server.Dispose());

    private static bool IsTaken(int port)
    {
        try
        {
            using var probe = new TcpClient(LiveServers.Host, port);
            return true;
        }
        catch (SocketException)
        {
            return false;
        }
    }

    private void Listen(int port, Func<TcpClient, Task> serve)
    {
        var listener = new TcpListener(IPAddress.Loopback, port);
        listener.Start();
        _servers.Add(listener);
        _ = Task.Run(async () =>
        {
            while (true)
            {
                var client = await listener.AcceptTcpClientAsync();
                _ = Task.Run(async () =>
                {
                    using (client)
                    {
                        await serve(client);
                    }
                });
            }
        });
    }

    /// <summary>To the real server. The file <c>freeze</c> stops all forwarding, as a dead network does.</summary>
    private static async Task ForwardAsync(TcpClient client)
    {
        using var target = new TcpClient();
        await target.ConnectAsync(LiveServers.Host, LiveServers.OpenSsh);
        await Task.WhenAny(CopyAsync(client.GetStream(), target.GetStream()), CopyAsync(target.GetStream(), client.GetStream()));
    }

    private static async Task CopyAsync(NetworkStream from, NetworkStream to)
    {
        var buffer = new byte[64 * 1024];
        while (await from.ReadAsync(buffer) is > 0 and var count)
        {
            while (File.Exists(LiveServers.FilePath("freeze")))
            {
                await Task.Delay(50);
            }

            await to.WriteAsync(buffer.AsMemory(0, count));
        }
    }
}
