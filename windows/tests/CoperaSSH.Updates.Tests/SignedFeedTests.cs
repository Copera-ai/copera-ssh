using System.Text;
using Velopack;

namespace CoperaSSH.Updates.Tests;

public sealed class SignedFeedTests : IDisposable
{
    private readonly DirectoryInfo _folder = Directory.CreateTempSubdirectory("copera-ssh-feed-");
    private readonly TestFeed _feed = new();

    private string MemoryFile => Path.Combine(_folder.FullName, "data", "updates.signed");

    public void Dispose() => _folder.Delete(recursive: true);

    /// <summary>Written out on purpose: installed copies trust this key and no other. It is the public key of the macOS updates.</summary>
    [Fact]
    public void A_normal_build_trusts_the_release_key()
    {
        Assert.Equal("cZ8bgwpxKcy17RyHci2a948qYHuwy4Cr1HEDq5Fs2wk=", UpdateKey.Release);
        Assert.Equal(UpdateKey.Release, UpdateKey.Current);
    }

    [Fact]
    public void A_signed_feed_is_read_and_unknown_fields_are_ignored()
    {
        var feed = _feed.Read(_feed.Make("F1.0.0 F1.0.1 D1.0.1", release: 7, contents: new string('a', 64), change: json =>
        {
            json["later"] = "something";
            json["feed"]!["Assets"]![0]!["Later"] = 1;
        }));
        Assert.Equal((7, 3), (feed.Release, feed.Assets.Count));
        Assert.Equal(new string('a', 64), feed.ContentsOf(SemanticVersion.Parse("1.0.1")));
        Assert.Null(feed.ContentsOf(SemanticVersion.Parse("1.0.2")));
        Assert.Equal(VelopackAssetType.Full, feed.FullPackage(SemanticVersion.Parse("1.0.1"))!.Type);
    }

    [Fact]
    public void Any_changed_byte_another_key_or_no_signature_is_refused()
    {
        var file = _feed.Make("F1.0.0");
        for (var i = 0; i < file.Length; i += 7)
        {
            var changed = (byte[])file.Clone();
            changed[i] ^= 1;
            Assert.Throws<FeedNotTrustedException>(() => _feed.Read(changed));
        }

        Assert.Throws<FeedNotTrustedException>(() => new TestFeed().Read(file));
        Assert.Throws<FeedNotTrustedException>(() => _feed.Read([.. file, (byte)' ']));
        Assert.Throws<FeedNotTrustedException>(() => _feed.Read(file[(Array.IndexOf(file, (byte)'\n') + 1)..]));
        Assert.Throws<FeedNotTrustedException>(() => _feed.Read([]));
        Assert.Throws<FeedNotTrustedException>(() => _feed.Read(Encoding.UTF8.GetBytes("<html>\nnot found</html>")));
    }

    [Theory]
    [InlineData("kind", "\"mac\"")]
    [InlineData("app", "\"other\"")]
    [InlineData("channel", "\"win-arm64\"")]
    [InlineData("release", "0")]
    [InlineData("release", "\"1\"")]
    [InlineData("feed", "null")]
    [InlineData("contents", "[]")]
    [InlineData("format", "null")]
    public void Something_else_signed_with_the_same_key_is_refused(string field, string value) =>
        Assert.Throws<FeedNotTrustedException>(() => _feed.Read(_feed.Make("F1.0.0", change: json => json[field] = System.Text.Json.Nodes.JsonNode.Parse(value))));

    [Theory]
    [InlineData("FileName", "\"../evil.nupkg\"")]
    [InlineData("FileName", "\"a\\\\b.nupkg\"")]
    [InlineData("FileName", "\"Update.exe\"")]
    [InlineData("SHA256", "null")]
    [InlineData("Size", "0")]
    public void Every_package_needs_a_plain_name_a_size_and_a_hash(string field, string value) =>
        Assert.Throws<FeedNotTrustedException>(() => _feed.Read(_feed.Make(
            "F1.0.0", change: json => json["feed"]!["Assets"]![0]![field] = System.Text.Json.Nodes.JsonNode.Parse(value))));

    [Fact]
    public void A_later_format_says_so() =>
        Assert.Throws<FeedTooNewException>(() => _feed.Read(_feed.Make("F1.0.0", change: json =>
        {
            json["format"] = 2;
            json.Remove("feed");
        })));

    [Fact]
    public void Text_after_the_json_is_refused() => Assert.Throws<FeedNotTrustedException>(() => _feed.Read(_feed.Sign("{} {}")));

    [Fact]
    public void An_older_genuine_feed_is_not_believed_again_not_even_after_a_restart()
    {
        var withdrawn = _feed.Read(_feed.Make("F1.0.0 F1.0.1", release: 5));
        var current = _feed.Read(_feed.Make("F1.0.0", release: 6));
        Assert.Same(withdrawn, Memory().Remember(withdrawn));
        Assert.Same(current, Memory().Remember(current));
        var log = new List<string>();
        var believed = Memory(log).Remember(withdrawn);
        Assert.Equal((6, 1), (believed.Release, believed.Assets.Count));
        Assert.Contains("older feed", Assert.Single(log), StringComparison.Ordinal);
    }

    public static TheoryData<string> Damage => ["missing", "empty", "garbage", "changed", "other key", "folder"];

    [Theory]
    [MemberData(nameof(Damage))]
    public void A_damaged_memory_counts_as_none_and_the_next_feed_replaces_it(string damage)
    {
        var high = _feed.Make("F1.0.0", release: 999);
        Memory().Remember(_feed.Read(high));
        File.Delete(MemoryFile);
        switch (damage)
        {
            case "empty": File.WriteAllBytes(MemoryFile, []); break;
            case "garbage": File.WriteAllText(MemoryFile, "999999999999"); break;
            case "changed": File.WriteAllBytes(MemoryFile, [.. high[..^1], (byte)'!']); break;
            case "other key": File.WriteAllBytes(MemoryFile, new TestFeed().Make("F1.0.0", release: 999)); break;
            case "folder": Directory.CreateDirectory(MemoryFile); break;
        }

        var memory = Memory();
        Assert.Null(memory.Newest);
        Assert.Equal(1, memory.Remember(_feed.Read(_feed.Make("F1.0.1"))).Release);
        Assert.Equal(damage == "folder" ? null : 1, Memory().Newest?.Release); // A folder cannot be replaced: this run still works.
    }

    [Fact]
    public void Without_a_file_it_remembers_for_this_run()
    {
        var memory = new FeedMemory(null, _feed.PublicKey, TestFeed.Channel, null);
        memory.Remember(_feed.Read(_feed.Make("F1.0.0", release: 3)));
        Assert.Equal(3, memory.Remember(_feed.Read(_feed.Make("F1.0.0", release: 2))).Release);
    }

    private FeedMemory Memory(List<string>? log = null) => new(MemoryFile, _feed.PublicKey, TestFeed.Channel, log is null ? null : log.Add);
}
