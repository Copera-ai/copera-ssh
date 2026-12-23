using System.Diagnostics;
using System.Runtime.Versioning;
using CoperaSSH.Crypto;

namespace CoperaSSH.Platform.Windows.Tests;

/// <summary>Another process holds a secret's file, as an antivirus does. Only Windows refuses access then.</summary>
[SupportedOSPlatform("windows")]
public sealed class LockedFileTests : IDisposable
{
    private const string Name = "fixture";

    private readonly string _directory = Directory.CreateTempSubdirectory("copera-ssh-tests-").FullName;
    private readonly SecretFolder _folder;

    public LockedFileTests() => _folder = new SecretFolder(_directory, new DpapiProtector());

    private string FilePath => Path.Combine(_directory, Name + ".bin");

    public void Dispose() => Directory.Delete(_directory, recursive: true);

    [WindowsFact]
    public void A_secret_locked_for_a_moment_is_read()
    {
        _folder.Write(Name, [1, 2, 3]);
        using var holder = Holder.Start(FilePath);
        holder.ReleaseSoon();
        AssertHolds([1, 2, 3]);
    }

    [WindowsFact]
    public void A_secret_locked_for_a_moment_is_replaced()
    {
        _folder.Write(Name, [1, 2, 3]);
        using var holder = Holder.Start(FilePath);
        holder.ReleaseSoon();
        _folder.Write(Name, [4, 5, 6]);
        AssertHolds([4, 5, 6]);
        Assert.Single(Directory.GetFiles(_directory));
    }

    [WindowsFact]
    public void A_secret_locked_for_a_moment_is_deleted()
    {
        _folder.Write(Name, [1, 2, 3]);
        using var holder = Holder.Start(FilePath);
        holder.ReleaseSoon();
        _folder.Delete(Name);
        Assert.Empty(Directory.GetFiles(_directory));
    }

    [WindowsFact]
    public void A_secret_that_stays_locked_is_an_error_and_keeps_its_value()
    {
        _folder.Write(Name, [1, 2, 3]);
        using (Holder.Start(FilePath))
        {
            Assert.Throws<SecretStoreException>(() => _folder.Read(Name)); // Not "there is no such secret".
            Assert.Throws<SecretStoreException>(() => _folder.Write(Name, [4, 5, 6]));
            Assert.Single(Directory.GetFiles(_directory));
        }

        AssertHolds([1, 2, 3]);
    }

    private void AssertHolds(byte[] expected)
    {
        using var secret = _folder.Read(Name);
        Assert.Equal(expected, secret!.Span);
    }

    /// <summary>A PowerShell that has the file open and shares it with nobody. No cmdlets: loading one can take a second.</summary>
    private sealed class Holder : IDisposable
    {
        private readonly Process _process;

        private Holder(Process process) => _process = process;

        public void Dispose()
        {
            _process.StandardInput.Close();
            _process.WaitForExit();
            _process.Dispose();
        }

        internal static Holder Start(string path)
        {
            var process = Process.Start(new ProcessStartInfo("powershell.exe")
            {
                ArgumentList =
                {
                    "-NoProfile",
                    "-NonInteractive",
                    "-Command",
                    $"$file = [IO.File]::Open('{path}', 'Open', 'Read', 'None'); [Console]::Out.WriteLine('locked'); "
                        + "if ([Console]::In.ReadLine()) { [Threading.Thread]::Sleep(150) }; $file.Dispose()",
                },
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
            })!;
            var holder = new Holder(process);
            Assert.Equal("locked", process.StandardOutput.ReadLine());
            Assert.ThrowsAny<IOException>(() => File.ReadAllBytes(path));
            return holder;
        }

        /// <summary>Within the time the store goes on trying, and not before its first try.</summary>
        internal void ReleaseSoon() => _process.StandardInput.WriteLine("release");
    }
}
