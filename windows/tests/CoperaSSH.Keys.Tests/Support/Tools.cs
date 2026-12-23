using System.Diagnostics;

namespace CoperaSSH.Keys.Tests;

/// <summary>Runs only where <c>ssh-keygen</c> is installed (macOS, Linux, and Windows with the OpenSSH client).</summary>
internal sealed class KeygenFactAttribute : FactAttribute
{
    public KeygenFactAttribute() => Skip = Workspace.HasKeygen ? null : "ssh-keygen is not installed";
}

/// <inheritdoc cref="KeygenFactAttribute"/>
internal sealed class KeygenTheoryAttribute : TheoryAttribute
{
    public KeygenTheoryAttribute() => Skip = Workspace.HasKeygen ? null : "ssh-keygen is not installed";
}

/// <summary>Runs only on macOS, whose LibreSSL still writes the old PEM formats by default.</summary>
internal sealed class LibreSslTheoryAttribute : TheoryAttribute
{
    public LibreSslTheoryAttribute() => Skip = OperatingSystem.IsMacOS() ? null : "needs the LibreSSL of macOS";
}

/// <summary>
/// A private temporary directory in which <c>ssh-keygen</c> and <c>openssl</c> run. It is also their home, so nothing of the
/// user's <c>.ssh</c> is read. Every key in it is made during the run.
/// </summary>
internal sealed class Workspace : IDisposable
{
    internal const string Passphrase = "correct horse battery staple";

    private static readonly string Keygen = OperatingSystem.IsWindows()
        ? Path.Combine(Environment.SystemDirectory, "OpenSSH", "ssh-keygen.exe")
        : "/usr/bin/ssh-keygen";

    private readonly string _path = Directory.CreateTempSubdirectory("ssh-key-tests-").FullName;

    internal static bool HasKeygen => File.Exists(Keygen);

    internal byte[] ReadBytes(string name) => File.ReadAllBytes(Path.Combine(_path, name));

    internal string ReadText(string name) => File.ReadAllText(Path.Combine(_path, name));

    internal void Write(string name, string text)
    {
        var path = Path.Combine(_path, name);
        File.WriteAllText(path, text);
        if (!OperatingSystem.IsWindows())
        {
            File.SetUnixFileMode(path, UnixFileMode.UserRead | UnixFileMode.UserWrite); // ssh-keygen insists.
        }
    }

    internal string RunKeygen(params string[] arguments) => Run(Keygen, arguments);

    internal string RunOpenSsl(params string[] arguments) => Run("/usr/bin/openssl", arguments);

    /// <summary>Makes a key pair in <c>id</c> and <c>id.pub</c>, and returns the private key text.</summary>
    internal string NewKey(string type, int bits, string passphrase = "", params string[] extra)
    {
        RunKeygen(["-q", "-t", type, "-b", $"{bits}", "-N", passphrase, "-C", "unit test", "-f", "id", .. extra]);
        return ReadText("id");
    }

    internal string Fingerprint(string name, string hash = "sha256") => RunKeygen("-l", "-E", hash, "-f", name).Split(' ')[1];

    /// <summary>The public key OpenSSH derives from a private key we wrote, without the comment.</summary>
    internal string PublicKeyOf(string privateKey, string passphrase = "")
    {
        Write("exported", privateKey);
        return WithoutComment(RunKeygen("-y", "-P", passphrase, "-f", "exported"));
    }

    internal static string WithoutComment(string publicLine) => string.Join(' ', publicLine.Trim().Split(' ').Take(2));

    /// <summary>Deletes the directory this instance made, and only that.</summary>
    public void Dispose() => Directory.Delete(_path, recursive: true);

    private string Run(string tool, IEnumerable<string> arguments)
    {
        var start = new ProcessStartInfo(tool, arguments)
        {
            WorkingDirectory = _path,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };
        start.Environment["HOME"] = _path;
        using var process = Process.Start(start)!;
        process.StandardInput.Close();
        var error = process.StandardError.ReadToEndAsync();
        var output = process.StandardOutput.ReadToEnd();
        process.WaitForExit();
        Assert.True(process.ExitCode == 0, $"{Path.GetFileName(tool)}: {error.Result}");
        return output;
    }
}
