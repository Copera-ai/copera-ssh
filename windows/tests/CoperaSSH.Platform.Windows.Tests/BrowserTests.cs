using System.Runtime.Versioning;

namespace CoperaSSH.Platform.Windows.Tests;

/// <summary>What is handed to the shell. Nothing is opened here, so it runs on every system.</summary>
[SupportedOSPlatform("windows")]
public class BrowserTests
{
    [Theory]
    [InlineData("https://copera.example/oauth/authorize?state=a", true)]
    [InlineData("http://127.0.0.1:8130/oauth/authorize", true)]
    [InlineData("http://[::1]:8130/oauth/authorize", true)]
    [InlineData("http://localhost:8130/oauth/authorize", true)]
    [InlineData("http://copera.example/oauth/authorize", false)]
    [InlineData("http://127.0.0.1.copera.example/", false)]
    [InlineData("http://127.0.0.1@copera.example/", false)]
    [InlineData("http://192.168.0.10/", false)]
    [InlineData("file:///C:/Windows/System32/calc.exe", false)]
    [InlineData("ftp://127.0.0.1/", false)]
    [InlineData("calculator:", false)]
    public void Only_https_and_plain_http_to_this_computer_open(string url, bool canOpen) =>
        Assert.Equal(canOpen, ShellBrowserLauncher.CanOpen(new Uri(url)));
}
