namespace CoperaSSH.Sftp.Tests;

public class NameTests
{
    /// <summary>Uploads must not replace files there: see RemoteFileSystem.Write.cs.</summary>
    [Theory]
    [InlineData("SSH-2.0-OpenSSH_for_Windows_9.5", "/", true)]
    [InlineData("SSH-2.0-9.42 FlowSsh: Bitvise SSH Server (WinSSHD)", "/files", true)]
    [InlineData("SSH-2.0-Other", "/C:/Users/x", true)]
    [InlineData("SSH-2.0-OpenSSH_10.0", "/srv/C:/x", false)]
    [InlineData(null, "/", false)]
    public void Windows_servers_are_recognised(string? version, string path, bool expected) =>
        Assert.Equal(expected, RemoteFileSystem.IsWindowsServer(version, path));

    [Theory]
    [InlineData("notes.txt")]
    [InlineData(".bashrc")]
    [InlineData("console.log")]
    [InlineData("com10.txt")]
    [InlineData("a b.c")]
    [InlineData("résumé 日本 👩‍💻")]
    public void Names_that_Windows_accepts_stay(string name)
    {
        Assert.Null(WindowsFileNames.GetProblem(name));
        Assert.Equal(name, WindowsFileNames.MakeSafe(name));
    }

    [Theory]
    [InlineData("", "_")]
    [InlineData(".", "_")]
    [InlineData("..", "__")]
    [InlineData("...", "___")]
    [InlineData("a/b\\c", "a_b_c")]
    [InlineData("..\\..\\evil.exe", ".._.._evil.exe")]
    [InlineData("C:\\Windows", "C__Windows")]
    [InlineData("notes.txt:hidden", "notes.txt_hidden")]
    [InlineData("what?.txt", "what_.txt")]
    [InlineData("tab\there", "tab_here")]
    [InlineData("dot.", "dot_")]
    [InlineData("space ", "space_")]
    [InlineData("a. .", "a___")]
    [InlineData("CON", "CON_")]
    [InlineData("con.txt", "con_.txt")]
    [InlineData("Aux.tar.gz", "Aux_.tar.gz")]
    [InlineData("nul .txt", "nul_.txt")]
    [InlineData("COM1", "COM1_")]
    [InlineData("lpt³.log", "lpt³_.log")]
    public void Other_names_are_repaired(string name, string expected)
    {
        Assert.NotNull(WindowsFileNames.GetProblem(name));
        Assert.Equal(expected, WindowsFileNames.MakeSafe(name));
        Assert.Null(WindowsFileNames.GetProblem(expected));
    }

    [Fact]
    public void Long_names_keep_their_extension()
    {
        var safe = WindowsFileNames.MakeSafe(new string('a', 400) + ".txt");

        Assert.Equal(WindowsFileNames.MaxLength, safe.Length);
        Assert.EndsWith("a.txt", safe, StringComparison.Ordinal);
        Assert.Null(WindowsFileNames.GetProblem(WindowsFileNames.MakeSafe(string.Concat(Enumerable.Repeat("👩", 300)))));
    }

    [Fact]
    public async Task Unique_names_count_up_before_the_extension()
    {
        HashSet<string> taken = ["a.tar 2.gz"];

        Assert.Equal("a.tar 3.gz", await FileNames.MakeUniqueAsync("a.tar.gz", name => Task.FromResult(taken.Contains(name))));
        Assert.Equal(".env 2", await FileNames.MakeUniqueAsync(".env", _ => Task.FromResult(false)));
    }

    [Theory]
    [InlineData("/a//b/./c/../d/", "/a/b/d")]
    [InlineData("/../..", "/")]
    [InlineData("a/b", "/a/b")]
    public void Remote_paths_are_normalized(string path, string expected) => Assert.Equal(expected, RemotePath.Normalize(path));

    [Fact]
    public void Remote_paths_split_and_join()
    {
        Assert.Equal(("/", "/a", "/"), (RemotePath.GetParent("/a"), RemotePath.GetParent("/a/b/"), RemotePath.GetParent("/")));
        Assert.Equal(("b", "/"), (RemotePath.GetName("/a/b/"), RemotePath.GetName("/")));
        Assert.Equal(["/", "/a", "/a/b c"], RemotePath.GetBreadcrumbs("/a/b c").Select(crumb => crumb.Path));
        Assert.Equal(("/x", "/a/x"), (RemotePath.Join("/", "x"), RemotePath.Join("/a", "x")));
        Assert.All(new[] { "", ".", "..", "a/b", "a\0b" }, name => Assert.NotNull(RemotePath.GetNameProblem(name)));
        Assert.Null(RemotePath.GetNameProblem("CON: \\ is fine here."));
    }

    [Fact]
    public void Permissions_read_and_print()
    {
        var mode = PermissionMode.ParseOctal("4755")!.Value;

        Assert.Equal(("4755", "rwsr-xr-x", true), (mode.Octal, mode.Symbolic, mode.SetUid));
        Assert.Equal("rwSr-xr-x", mode.With(PermissionScope.Owner, PermissionBits.Execute, on: false).Symbolic);
        Assert.Equal(("000", "---------"), (new PermissionMode(0).Octal, new PermissionMode(0).Symbolic));
        Assert.Equal("644", PermissionMode.ParseOctal(" 0644 ")!.Value.Octal);
        Assert.Equal((short)2775, PermissionMode.ParseOctal("2775")!.Value.ToDecimalDigits());
        Assert.All(new[] { "", "64", "888", "06444", "-64" }, text => Assert.Null(PermissionMode.ParseOctal(text)));
    }

    [Theory]
    [InlineData("SSH-2.0-OpenSSH_for_Windows_9.5", true)]
    [InlineData("SSH-2.0-OpenSSH_for_Windows_10.0p2 Win32-OpenSSH-GitHub", true)]
    [InlineData("SSH-2.0-OpenSSH_for_Windows_8.6", false)]
    [InlineData("SSH-2.0-OpenSSH_for_Windows_x", false)]
    [InlineData("SSH-2.0-OpenSSH_9.9", false)]
    [InlineData("SSH-2.0-9.99 FlowSsh: Bitvise SSH Server (WinSSHD) 9.99", false)]
    [InlineData(null, false)]
    public void Only_tested_servers_are_trusted_to_tell_junctions(string? version, bool expected) =>
        Assert.Equal(expected, RemoteFileSystem.IsKnownToTellJunctions(version));

    [Theory]
    [InlineData("/sys/class/net/eth0/mtu", true)]
    [InlineData("/system/file", false)]
    [InlineData("/home/sys/file", false)]
    public void Only_the_files_of_sys_may_hold_less_than_they_say(string path, bool expected) =>
        Assert.Equal(expected, RemoteFileSystem.SaysTooMuch(path));
}
