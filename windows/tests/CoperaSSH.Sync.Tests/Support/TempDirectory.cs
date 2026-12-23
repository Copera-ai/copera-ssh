namespace CoperaSSH.Sync.Tests;

/// <summary>A folder of one test, deleted at its end.</summary>
internal sealed class TempDirectory : IDisposable
{
    internal string Path { get; } = Directory.CreateTempSubdirectory("copera-ssh-tests-").FullName;

    public void Dispose() => Directory.Delete(Path, recursive: true);
}
