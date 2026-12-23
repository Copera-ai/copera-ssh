using CoperaSSH.Core;

namespace CoperaSSH.Ssh.Tests;

/// <summary>The minimum belongs to the whole process, so nothing else runs meanwhile.</summary>
[CollectionDefinition(nameof(ThreadPoolTests), DisableParallelization = true)]
[Collection(nameof(ThreadPoolTests))]
public sealed class ThreadPoolTests
{
    [Theory]
    [InlineData(4, SshTransport.MinThreads)]
    [InlineData(SshTransport.MinThreads + 50, SshTransport.MinThreads + 50)]
    public async Task The_transport_raises_the_minimum_and_never_lowers_it(int before, int after)
    {
        ThreadPool.GetMinThreads(out var workers, out var ports);
        try
        {
            Assert.True(ThreadPool.SetMinThreads(before, ports));

            await using var transport = new SshTransport(new InMemoryKnownHostsStore());

            ThreadPool.GetMinThreads(out var raised, out var portsAfter);
            Assert.Equal(after, raised);
            Assert.Equal(ports, portsAfter);
        }
        finally
        {
            ThreadPool.SetMinThreads(workers, ports);
        }
    }
}
