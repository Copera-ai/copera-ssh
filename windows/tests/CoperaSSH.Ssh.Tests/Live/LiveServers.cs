using System.Text;
using CoperaSSH.Keys;

namespace CoperaSSH.Ssh.Tests.Live;

/// <summary>
/// Needs the servers of <c>windows/tests/servers</c> on this machine: run <c>start.sh</c> with an empty directory, and
/// set <c>COPERA_SSH_LIVE</c> to it. Skipped otherwise.
/// </summary>
[AttributeUsage(AttributeTargets.Method)]
internal sealed class LiveFactAttribute : FactAttribute
{
    public LiveFactAttribute() => Skip = LiveServers.IsAvailable ? null : "COPERA_SSH_LIVE is not set";
}

[AttributeUsage(AttributeTargets.Method)]
internal sealed class LiveTheoryAttribute : TheoryAttribute
{
    public LiveTheoryAttribute() => Skip = LiveServers.IsAvailable ? null : "COPERA_SSH_LIVE is not set";
}

/// <summary>One at a time: some tests freeze a server or measure time.</summary>
[CollectionDefinition(nameof(LiveServers), DisableParallelization = true)]
public sealed class LiveServersGroup : ICollectionFixture<ScriptedServers>;

/// <summary>The ports and fictitious users of <c>test_servers.py</c>.</summary>
internal static class LiveServers
{
    internal const string Host = "127.0.0.1";
    internal const string Password = "test-password";
    internal const string Code = "246810";
    internal const string Passphrase = "test pass";

    internal const int Modern = 8022;
    internal const int LegacyOnly = 8023;
    internal const int Silent = 8024;
    internal const int Freezable = 8025;
    internal const int OtherHostKey = 8027;
    internal const int EarlyEnd = 8028;
    internal const int NoTypes = 8029;
    internal const int SilentlyFull = 8030;
    internal const int SaysMore = 8031;
    internal const int OldWindows = 8032;
    internal const int Twice = 8033;
    internal const int OpenSsh = 8122;

    /// <summary>The real server without the extension that renames over a file. Not on Windows.</summary>
    internal const int NoRenameOver = 8123;

    private static readonly string? Directory = Environment.GetEnvironmentVariable("COPERA_SSH_LIVE");

    internal static bool IsAvailable => !string.IsNullOrEmpty(Directory);

    /// <summary>Whether <c>test_servers.py</c> runs. Its server also has SFTP and keys, which <see cref="ScriptedServer"/> has not.</summary>
    internal static bool HasPython => File.Exists(FilePath("fake.pid"));

    internal static string ReadFile(string name) => File.ReadAllText(FilePath(name));

    internal static string FilePath(string name) => Path.Join(Directory, name);

    internal static SshIdentity Identity(string name, string? passphrase = null) =>
        new(name, ParsedPrivateKey.Parse(ReadFile(name)), passphrase);

    /// <summary>A user of the fake server: <c>pw</c>, <c>kbd</c>, <c>kbd2</c>, <c>key</c> or <c>multi</c>.</summary>
    internal static ConnectionRequest Fake(string user, FakePrompts prompts, int port = Modern) =>
        new() { Host = Host, Port = port, Username = user, Prompts = prompts, Keepalive = Keepalive.Off };

    /// <summary>The real OpenSSH server, as the current user.</summary>
    internal static ConnectionRequest Real(string key = "ed25519", int port = OpenSsh, FakePrompts? prompts = null) => new()
    {
        Host = Host,
        Port = port,
        Username = Environment.UserName,
        Identity = Identity(key),
        Prompts = prompts ?? new FakePrompts(),
        Keepalive = Keepalive.Off,
    };
}

/// <summary>Collects the output of a session.</summary>
internal sealed class OutputReader
{
    private readonly StringBuilder _text = new();
    private readonly Lock _lock = new();

    internal OutputReader(ITerminalChannel channel) => Finished = Task.Run(async () =>
    {
        await foreach (var chunk in channel.ReadOutputAsync())
        {
            lock (_lock)
            {
                _text.Append(Encoding.UTF8.GetString(chunk.Span));
            }
        }
    });

    internal Task Finished { get; }

    internal string Text
    {
        get
        {
            lock (_lock)
            {
                return _text.ToString();
            }
        }
    }

    internal Task Until(string marker) => UiThread.Until(() => Text.Contains(marker, StringComparison.Ordinal));
}
