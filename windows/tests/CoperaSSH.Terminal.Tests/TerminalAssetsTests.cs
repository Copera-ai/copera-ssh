using System.Security.Cryptography;
using System.Text.RegularExpressions;

namespace CoperaSSH.Terminal.Tests;

public partial class TerminalAssetsTests
{
    /// <summary>The files of the npm packages, unchanged. An update changes these lines and the licence file.</summary>
    [Theory]
    [InlineData("xterm.js", "14903579ff54664cd72f8e8699e6961a6272c21863ec1c3b118cdc8af5d4a972")]
    [InlineData("xterm.css", "854a7c0fb70e8b1a083c16797ab827299fb18744f5ad34f227b48337e33293c6")]
    [InlineData("addon-fit.js", "ba3ea256ce0620a0992a197d6c9baea64823fc93d8da07a9e366ca9943c18527")]
    [InlineData("addon-unicode11.js", "72353b5178e1a7382716df1cfedf8ab070eea655d38995bb9f4f284fe56e2f2b")]
    [InlineData("addon-web-links.js", "b74864125ef3889753b94e61eb4dabb99b2a27f920f0c9a7bd53cbe6d10f032a")]
    [InlineData("addon-webgl.js", "b85f8d4b3e9756bebb757e3fe47134d70f03ea3d6b187624426d2e2b65dec06c")]
    public void Bundled_scripts_are_the_pinned_ones(string name, string sha256) =>
        Assert.Equal(sha256, Convert.ToHexStringLower(SHA256.HashData(File.ReadAllBytes(PathOf(name)))));

    [Fact]
    public void The_page_may_load_only_its_own_files()
    {
        var html = File.ReadAllText(PathOf("index.html"));
        var policy = Policy().Match(html).Groups[1].Value;

        Assert.StartsWith("default-src 'none'; script-src 'self';", policy, StringComparison.Ordinal);
        Assert.Contains("connect-src 'none'", policy, StringComparison.Ordinal);
        Assert.DoesNotContain("unsafe-eval", policy, StringComparison.Ordinal);
        Assert.DoesNotContain("http", policy, StringComparison.Ordinal);
        Assert.DoesNotContain("<script>", html, StringComparison.Ordinal);
        Assert.All(Files().Matches(html).Select(match => match.Groups[1].Value), name => Assert.True(File.Exists(PathOf(name)), name));
    }

    [Fact]
    public void The_licences_of_the_bundled_scripts_are_there()
    {
        var licences = File.ReadAllText(PathOf("THIRD-PARTY-LICENSES.txt"));

        Assert.Contains("xterm.js", licences, StringComparison.Ordinal);
        Assert.Contains("Permission is hereby granted", licences, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("https://terminal.example/index.html", true)]
    [InlineData("https://terminal.example/other.html", false)]
    [InlineData("http://terminal.example/index.html", false)]
    [InlineData("https://terminal.example.evil.test/index.html", false)]
    [InlineData("about:blank", false)]
    [InlineData("", false)]
    public void Only_the_page_itself_is_trusted(string address, bool expected) => Assert.Equal(expected, TerminalPage.IsPage(address));

    private static string PathOf(string name) => Path.Join(TerminalPage.Folder, name);

    [GeneratedRegex("Content-Security-Policy\" content=\"([^\"]*)\"")]
    private static partial Regex Policy();

    [GeneratedRegex("(?:src|href)=\"([^\"]*)\"")]
    private static partial Regex Files();
}
