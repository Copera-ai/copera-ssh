namespace CoperaSSH.Core.Tests;

public class QuickConnectTests
{
    [Theory]
    [InlineData("ssh deploy@web.example.com -p 2222", "web.example.com", "deploy", 2222)]
    [InlineData("deploy@web.example.com:2200", "web.example.com", "deploy", 2200)]
    [InlineData("web.example.com", "web.example.com", null, null)]
    [InlineData("  192.0.2.12  ", "192.0.2.12", null, null)]
    [InlineData("ssh -p 2022 -l ops 198.51.100.4", "198.51.100.4", "ops", 2022)]
    [InlineData("[2001:db8::1]:2222", "2001:db8::1", null, 2222)]
    [InlineData("ops@[2001:db8::1]", "2001:db8::1", "ops", null)]
    [InlineData("2001:db8::1", "2001:db8::1", null, null)]
    [InlineData("ssh -p 2222 web.example.com:2200", "web.example.com", null, 2222)]
    [InlineData("ssh -l ops deploy@web.example.com", "web.example.com", "ops", null)]
    [InlineData("first@second@web.example.com", "web.example.com", "first@second", null)]
    public void Parses(string text, string address, string? username, int? port) =>
        Assert.Equal(new QuickConnectTarget(address, username, port), QuickConnectTarget.Parse(text));

    [Theory]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData("ssh")]
    [InlineData("-x host.example.com")]
    [InlineData("web.example.com:99999")]
    [InlineData("web.example.com:0")]
    [InlineData("web.example.com:+22")]
    [InlineData("web.example.com:")]
    [InlineData("web.example.com:port")]
    [InlineData("a b")]
    [InlineData("ssh -p")]
    [InlineData("ssh -p abc web.example.com")]
    [InlineData("ssh -p 70000 web.example.com")]
    [InlineData("-l")]
    [InlineData("@web.example.com")]
    [InlineData("deploy@")]
    [InlineData("deploy@-oProxyCommand=x")]
    [InlineData("[2001:db8::1]:99999")]
    [InlineData("[2001:db8::1]x")]
    [InlineData("[::1")]
    [InlineData("[]")]
    [InlineData("web.example.com/path")]
    public void Rejects(string text) => Assert.Null(QuickConnectTarget.Parse(text));

    [Fact]
    public void The_title_leaves_out_the_default_port()
    {
        Assert.Equal("web.example.com", new QuickConnectTarget("web.example.com").Title);
        Assert.Equal("deploy@web.example.com", new QuickConnectTarget("web.example.com", "deploy", 22).Title);
        Assert.Equal("deploy@web.example.com:2222", new QuickConnectTarget("web.example.com", "deploy", 2222).Title);
    }
}
