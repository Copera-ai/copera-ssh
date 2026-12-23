using System.IO.Compression;

namespace CoperaSSH.Updates.Tests;

public sealed class PackageContentsTests
{
    private static readonly (string, string)[] Files = [("lib/app/App.exe", "program"), ("lib/app/terminal/index.html", "page"), ("a.nuspec", "about")];

    [Fact]
    public void Compression_order_and_listed_folders_do_not_matter()
    {
        var expected = Digest(TestFeed.Zip(CompressionLevel.Optimal, Files));
        Assert.Equal(expected, Digest(TestFeed.Zip(CompressionLevel.NoCompression, [.. Files.Reverse()])));
        Assert.Equal(expected, Digest(TestFeed.Zip(CompressionLevel.Optimal, [("lib/", ""), ("lib/app/", ""), .. Files])));
    }

    /// <summary>The scripts sign this value and installed apps compute it: its definition must not change.</summary>
    [Fact]
    public void The_digest_is_of_one_line_for_each_file()
    {
        var lines = "ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb 1 B\n"
            + "ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb 1 a\n";
        Assert.Equal(
            Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(lines))),
            Digest(TestFeed.Zip(CompressionLevel.Fastest, ("a", "a"), ("B", "a"))));
    }

    [Fact]
    public void A_changed_extra_missing_or_renamed_file_changes_it()
    {
        var digests = new[]
        {
            Files,
            [("lib/app/App.exe", "program"), ("lib/app/terminal/index.html", "evil"), ("a.nuspec", "about")],
            [.. Files, ("lib/app/evil.dll", "evil")],
            Files[..2],
            [Files[0], Files[1], ("A.nuspec", "about")],
        }.Select(files => Digest(TestFeed.Zip(CompressionLevel.Optimal, files)));
        Assert.Equal(5, digests.Distinct().Count());
    }

    [Theory]
    [InlineData("a.nuspec")] // Twice.
    [InlineData("A.NUSPEC")]
    [InlineData("lib\\app\\App.exe")]
    [InlineData("lib/app//App.exe")]
    [InlineData("lib/./app/App.exe")]
    [InlineData("lib/app/App.exe.")]
    [InlineData("lib/app/App.exe ")]
    [InlineData("lib/app/App.exe:stream")]
    [InlineData("../evil.exe")]
    [InlineData("lib/../../evil.exe")]
    [InlineData("/evil.exe")]
    [InlineData("C:/evil.exe")]
    [InlineData("lib/app/evil\n.exe")]
    [InlineData("a.nuspec/")]
    [InlineData("empty/")]
    [InlineData("LIB/")]
    public void A_name_that_could_mean_something_else_is_refused(string name) =>
        Assert.Throws<UpdateRejectedException>(() => Digest(TestFeed.Zip(CompressionLevel.Optimal, [.. Files, (name, "")])));

    [Fact]
    public void A_file_that_is_not_a_zip_is_refused()
    {
        Assert.Throws<UpdateRejectedException>(() => Digest([1, 2, 3]));
        var cut = TestFeed.Zip(CompressionLevel.Optimal, Files);
        Assert.Throws<UpdateRejectedException>(() => Digest(cut[..(cut.Length / 2)]));
    }

    private static string Digest(byte[] package) => PackageContents.Digest(new MemoryStream(package));
}
