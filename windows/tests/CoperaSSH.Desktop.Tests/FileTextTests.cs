using CoperaSSH.Sftp;

namespace CoperaSSH.Desktop.Tests;

public sealed class FileTextTests
{
    [Theory]
    [InlineData(0, "0 bytes")]
    [InlineData(1, "1 byte")]
    [InlineData(999, "999 bytes")]
    [InlineData(9_400, "9.4 KB")]
    [InlineData(150_000, "150 KB")]
    [InlineData(999_960, "1.0 MB")]
    [InlineData(2_500_000_000, "2.5 GB")]
    public void Sizes(long bytes, string text) =>
        Assert.Equal(text, FileText.Bytes(bytes).Replace(',', '.'));

    [Theory]
    [InlineData(7.2, "8 s left")]
    [InlineData(185, "3 min 05 s left")]
    [InlineData(3720, "1 h 02 min left")]
    public void Time_left(double seconds, string text) => Assert.Equal(text, FileText.TimeLeft(TimeSpan.FromSeconds(seconds)));

    [Theory]
    [InlineData("data.json", "JSON file")]
    [InlineData(".bashrc", "File")]
    [InlineData("Makefile", "File")]
    public void Kinds_of_files(string name, string kind) =>
        Assert.Equal(kind, FileText.Kind(new FileEntry { Name = name, Path = "/" + name, Kind = FileKind.File }));

    [Theory]
    [InlineData(0, 0, "Done")]
    [InlineData(1, 0, "Done · 1 link skipped")]
    [InlineData(0, 2, "Done · 2 special files skipped")]
    [InlineData(2, 1, "Done · 2 links and 1 special file skipped")]
    public void A_finished_copy_says_what_it_left_out(int links, int others, string text)
    {
        var files = new LocalFileSystem();
        Assert.Equal(text, FileText.Status(new TransferProgress
        {
            Request = new TransferRequest(files, "/a", files, "/b"),
            Name = "a",
            DestinationPath = "/b/a",
            State = TransferState.Completed,
            Notes = new TransferNotes([.. Enumerable.Repeat("x", links)], []) { SkippedOthers = [.. Enumerable.Repeat("y", others)] },
        }));
    }

    [Fact]
    public void Links_say_where_they_lead()
    {
        var link = new FileEntry
        {
            Name = "www",
            Path = "/www",
            Kind = FileKind.Link,
            TargetIsDirectory = true,
            LinkTarget = "/srv/www",
            Permissions = new PermissionMode(511),
        };
        Assert.Equal("Link to folder", FileText.Kind(link));
        Assert.Equal("lrwxrwxrwx → /srv/www", FileText.Permissions(link));
        Assert.Equal("--", FileText.Size(link));
    }
}
