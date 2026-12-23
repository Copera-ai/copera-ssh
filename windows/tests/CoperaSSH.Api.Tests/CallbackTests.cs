using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace CoperaSSH.Api.Tests;

public class CallbackTests
{
    private const string Host = "127.0.0.1:5123";

    private readonly CallbackValidator _validator = new(Host, "good-state");

    [Theory]
    [InlineData("/oauth/callback?code=abc&state=good-state", "abc", null)]
    [InlineData("/oauth/callback?state=good-state&code=a%2Bb", "a+b", null)]
    [InlineData("/oauth/callback?error=access_denied&state=good-state", null, "access_denied")]
    public void A_code_or_an_error_with_the_right_state_is_accepted(string target, string? code, string? error) =>
        Assert.Equal(new CallbackOutcome(code, error), Check(target).Outcome);

    [Theory]
    [InlineData("/oauth/callback?code=abc&state=good-statf", 400)]
    [InlineData("/oauth/callback?code=abc", 400)]
    [InlineData("/oauth/callback?code=abc&state=", 400)]
    [InlineData("/oauth/callback?code=abc&state=good-state&state=good-state", 400)]
    [InlineData("/oauth/callback?code=a&error=b&state=good-state", 400)]
    [InlineData("/oauth/callback?state=good-state", 400)]
    [InlineData("/oauth/callback?code=&state=good-state", 400)]
    [InlineData("/oauth/callback?code=a&code=b&state=good-state", 400)]
    [InlineData("http://evil/oauth/callback", 400)]
    [InlineData("/favicon.ico", 404)]
    [InlineData("/oauth/callback/x?code=a&state=good-state", 404)]
    public void Anything_else_is_refused(string target, int status) => Assert.Equal((null, status), Check(target));

    [Theory]
    [InlineData("localhost:5123")]
    [InlineData("127.0.0.1:5124")]
    [InlineData("evil.example")]
    [InlineData()]
    [InlineData(Host, Host)]
    public void The_host_must_be_the_listener_itself(params string[] hosts) =>
        Assert.Equal((null, 400), Check("/oauth/callback?code=abc&state=good-state", hosts: hosts));

    [Theory]
    [InlineData("POST")]
    [InlineData("HEAD")]
    [InlineData("get")]
    public void Only_get_is_allowed(string method) =>
        Assert.Equal((null, 405), Check("/oauth/callback?code=abc&state=good-state", method));

    [Fact]
    public void A_second_callback_is_gone_but_a_wrong_state_learns_nothing()
    {
        Assert.Equal((null, 410), Check("/oauth/callback?code=abc&state=good-state", accepting: false));
        Assert.Equal((null, 400), Check("/oauth/callback?code=abc&state=nope", accepting: false));
    }

    [Fact]
    public void The_request_head_is_parsed_strictly()
    {
        static HttpRequestHead? Parse(string text) => HttpRequestHead.Parse(Encoding.UTF8.GetBytes(text));

        var head = Parse("GET /oauth/callback?code=1 HTTP/1.1\r\nHost: 127.0.0.1:5123\r\nX-A:  b \r\n\r\nbody")!;
        Assert.Equal(("GET", "/oauth/callback?code=1"), (head.Method, head.Target));
        Assert.Equal([Host, "b"], [.. head.Values("host"), .. head.Values("x-a")]);
        Assert.Null(Parse("GET / HTTP/1.1\r\nHost: x\r\n"));
        Assert.Null(Parse("GARBAGE\r\n\r\n"));
        Assert.Null(Parse("GET / HTTP/1.1\r\nno-colon\r\n\r\n"));
    }

    [Fact]
    public void Pages_are_static_and_locked_down()
    {
        var page = Encoding.UTF8.GetString(CallbackPages.Render(CallbackPage.SignedIn, "App <SSH>"));
        Assert.StartsWith("HTTP/1.1 200 OK\r\n", page, StringComparison.Ordinal);
        Assert.Contains("Content-Security-Policy: default-src 'none'", page, StringComparison.Ordinal);
        Assert.Contains("App &lt;SSH&gt;", page, StringComparison.Ordinal);
        Assert.All(["<SSH>", "http://", "https://"], text => Assert.DoesNotContain(text, page, StringComparison.Ordinal));
        Assert.EndsWith("Connection: close\r\nAllow: GET\r\n\r\n", Encoding.UTF8.GetString(CallbackPages.Empty(405)), StringComparison.Ordinal);
    }

    /// <summary>It takes the code out of the address bar; the CSP allows this very text and no other script.</summary>
    [Fact]
    public void The_one_script_of_a_page_is_the_one_its_CSP_allows()
    {
        var page = Encoding.UTF8.GetString(CallbackPages.Render(CallbackPage.SignedIn));
        var script = Assert.Single(Regex.Matches(page, "<script>(.*?)</script>")).Groups[1].Value;
        Assert.Equal("history.replaceState(null,'',location.pathname)", script);
        var hash = Convert.ToBase64String(SHA256.HashData(Encoding.UTF8.GetBytes(script)));
        Assert.Contains($"; script-src 'sha256-{hash}';", page, StringComparison.Ordinal);
        Assert.Equal(1, page.Split("<script").Length - 1);
    }

    private (CallbackOutcome? Outcome, int Status) Check(string target, string method = "GET", bool accepting = true, string[]? hosts = null)
    {
        var (outcome, status) = _validator.Check(new HttpRequestHead(method, target, [.. (hosts ?? [Host]).Select(host => ("Host", host))]), accepting);
        return (outcome, status);
    }
}
