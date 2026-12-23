namespace CoperaSSH.Updates.Tests;

public sealed class UpdateFeedTests
{
    /// <summary>Written out on purpose: installed copies keep reading this address, so changing it cuts them off.</summary>
    [Fact]
    public void The_default_feed_is_the_fixed_release_and_never_latest() =>
        Assert.Equal("https://github.com/Copera-ai/copera-ssh/releases/download/windows-feed", UpdateFeed.DefaultUrl);

    [Theory]
    [InlineData("http://127.0.0.1:8000", "http://127.0.0.1:8000")]
    [InlineData("http://127.0.0.1:8000/feed/", "http://127.0.0.1:8000/feed")]
    [InlineData("http://localhost:8000", "http://localhost:8000")]
    [InlineData("http://[::1]:8000", "http://[::1]:8000")]
    public void A_loopback_address_is_used_for_this_launch(string value, string expected)
    {
        Assert.Equal(expected, UpdateFeed.FromArguments(["--other", UpdateFeed.Option, value]));
        Assert.Equal(expected, UpdateFeed.FromArguments([$"{UpdateFeed.Option}={value}"]));
    }

    [Theory]
    [InlineData("")]
    [InlineData("feed")]
    [InlineData("https://127.0.0.1:8000")]
    [InlineData("file:///C:/feed")]
    [InlineData("\\\\server\\share")]
    [InlineData("http://192.168.0.10:8000")]
    [InlineData("http://0.0.0.0:8000")]
    [InlineData("http://example.com")]
    [InlineData("http://127.0.0.1.example.com")]
    [InlineData("http://localhost.example.com")]
    [InlineData("http://127.0.0.1@example.com")]
    [InlineData("http://user@127.0.0.1:8000")]
    [InlineData("http://127.0.0.1:8000/?to=example.com")]
    public void Anything_else_is_refused_and_logged(string value)
    {
        var log = new List<string>();
        Assert.Equal(UpdateFeed.DefaultUrl, UpdateFeed.FromArguments([UpdateFeed.Option, value], log.Add));
        Assert.Contains("ignored", Assert.Single(log), StringComparison.Ordinal);
    }

    [Fact]
    public void Without_the_option_or_its_value_the_default_is_used()
    {
        Assert.Equal(UpdateFeed.DefaultUrl, UpdateFeed.FromArguments([]));
        Assert.Equal(UpdateFeed.DefaultUrl, UpdateFeed.FromArguments([UpdateFeed.Option]));
    }
}
