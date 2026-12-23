using System.Collections.Concurrent;
using System.Net;
using static CoperaSSH.Api.Tests.FakeCopera;

namespace CoperaSSH.Api.Tests;

/// <summary>The whole sign-in, against a real listener on 127.0.0.1 and a fake Copera.</summary>
public class SignInTests
{
    private const string Grant =
        """{"access_token":"a1","refresh_token":"r1","expires_in":3600,"token_type":"Bearer","scope":"access_ssh","account":{"name":"Ada","email":"ada@example.test","workspace_name":"Acme"}}""";

    private readonly InMemoryTokenStore _store = new();

    [Fact]
    public async Task The_code_is_exchanged_with_the_verifier_and_the_tokens_are_stored()
    {
        using var server = new FakeCopera(_ => Json(Grant));
        using var client = server.Client(_store, new FixedTime(FixedTime.Start));
        var browser = new Browser(state => $"code=the-code&state={state}");
        Assert.Equal(new CoperaAccount("Ada", "ada@example.test", "Acme"), await client.SignInAsync(browser));
        Assert.Equal(Tokens(expiresAt: FixedTime.Start.AddHours(1)), _store.Load());

        Assert.Equal(Origin + "/oauth/authorize", browser.Opened!.GetLeftPart(UriPartial.Path));
        Assert.Contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A", browser.Opened.Query, StringComparison.Ordinal);
        var query = browser.Query;
        Assert.Equal(
            ("code", "copera-ssh", "S256", Origin + "/ssh", "access_ssh"),
            (query["response_type"], query["client_id"], query["code_challenge_method"], query["resource"], query["scope"]));
        Assert.Equal((43, 43), (query["state"].Length, query["code_challenge"].Length));

        var exchange = Assert.Single(server.To("/oauth/token")).Form;
        Assert.Equal(
            ("authorization_code", "the-code", "copera-ssh", query["redirect_uri"], Origin + "/ssh"),
            (exchange["grant_type"], exchange["code"], exchange["client_id"], exchange["redirect_uri"], exchange["resource"]));
        Assert.Equal(query["code_challenge"], CoperaOAuth.Challenge(exchange["code_verifier"]));

        var (status, page) = await browser.Answer;
        Assert.Equal(HttpStatusCode.OK, status);
        Assert.Contains("<h1>Signed in</h1>", page, StringComparison.Ordinal);
        using var http = new HttpClient();
        await Assert.ThrowsAsync<HttpRequestException>(() => http.GetAsync(new Uri(query["redirect_uri"])));
    }

    /// <summary>The example of RFC 7636, appendix B.</summary>
    [Fact]
    public void The_challenge_matches_the_rfc() => Assert.Equal(
        "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", CoperaOAuth.Challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"));

    [Fact]
    public async Task Cancelling_in_the_browser_is_said_there_too()
    {
        using var server = new FakeCopera(_ => Json(Grant));
        var browser = new Browser(state => $"error=access_denied&state={state}");
        var exception = await Fails(server, browser);
        Assert.Equal((SignInError.Denied, "Sign-in was cancelled in the browser."), (exception.Error, exception.Message));
        Assert.Contains("cancelled", (await browser.Answer).Page, StringComparison.Ordinal);
        Assert.Empty(server.Requests);
    }

    [Fact]
    public async Task A_failed_exchange_shows_the_failed_page()
    {
        using var server = new FakeCopera(_ => Error(400, "INVALID_GRANT"));
        var browser = new Browser(state => $"code=c&state={state}");
        Assert.Equal(400, (await Fails(server, browser)).Status);
        Assert.Contains("failed", (await browser.Answer).Page, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Forged_callbacks_are_refused_and_the_real_one_still_wins()
    {
        using var server = new FakeCopera(_ => Json(Grant));
        using var client = server.Client(_store);
        ConcurrentQueue<HttpStatusCode> refused = [];
        var browser = new Browser(state => $"code=good&state={state}")
        {
            Before = async (http, callback) =>
            {
                refused.Enqueue((await http.GetAsync(new Uri(callback.GetLeftPart(UriPartial.Path) + "?code=evil&state=guess"))).StatusCode);
                refused.Enqueue((await http.PostAsync(callback, null)).StatusCode);
                using var huge = new HttpRequestMessage(HttpMethod.Get, callback) { Headers = { { "X-Huge", new string('x', 20_000) } } };
                refused.Enqueue((await http.SendAsync(huge)).StatusCode);
            },
        };
        await client.SignInAsync(browser);
        Assert.Equal([HttpStatusCode.BadRequest, HttpStatusCode.MethodNotAllowed, HttpStatusCode.RequestHeaderFieldsTooLarge], refused);
        Assert.Equal("good", Assert.Single(server.To("/oauth/token")).Form["code"]);
    }

    [Fact]
    public async Task A_second_callback_is_gone()
    {
        Uri? callback = null;
        HttpStatusCode? second = null;
        using var server = new FakeCopera(async _ =>
        {
            using var http = new HttpClient();
            second = (await http.GetAsync(callback)).StatusCode;
            return Json(Grant);
        });
        using var client = server.Client(_store);
        await client.SignInAsync(new Browser(state => $"code=good&state={state}")
        {
            Before = (_, url) =>
            {
                callback = url;
                return Task.CompletedTask;
            },
        });
        Assert.Equal(HttpStatusCode.Gone, second);
        Assert.Single(server.Requests);
    }

    [Fact]
    public async Task Nobody_in_the_browser_no_browser_and_giving_up()
    {
        using var server = new FakeCopera(_ => Json(Grant));
        Assert.Equal(SignInError.TimedOut, (await Fails(server, new Browser(null), TimeSpan.FromMilliseconds(50))).Error);
        Assert.Equal(SignInError.BrowserUnavailable, (await Fails(server, new Browser(null) { Opens = false })).Error);
        using var client = server.Client(_store);
        using var cancel = new CancellationTokenSource(50);
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => client.SignInAsync(new Browser(null), null, cancel.Token));
        Assert.Empty(server.Requests);
    }

    private async Task<SignInException> Fails(FakeCopera server, Browser browser, TimeSpan? timeout = null)
    {
        using var client = server.Client(_store);
        var exception = await Assert.ThrowsAsync<SignInException>(() => client.SignInAsync(browser, timeout));
        Assert.Null(_store.Load());
        return exception;
    }

    /// <summary>Stands in for the user: follows the redirect Copera would send, on a real connection.</summary>
    private sealed class Browser(Func<string, string>? callback) : IBrowserLauncher
    {
        internal bool Opens { get; init; } = true;

        internal Func<HttpClient, Uri, Task>? Before { get; init; }

        internal Uri? Opened { get; private set; }

        internal Task<(HttpStatusCode Status, string Page)> Answer { get; private set; } = Task.FromResult((default(HttpStatusCode), ""));

        internal Dictionary<string, string> Query => new SeenRequest("GET", Opened!, null, null, null, null, "").Query;

        public Task<bool> OpenAsync(Uri url)
        {
            Opened = url;
            if (callback is not null)
            {
                Answer = FollowAsync(new Uri($"{Query["redirect_uri"]}?{callback(Query["state"])}"));
            }

            return Task.FromResult(Opens);
        }

        private async Task<(HttpStatusCode, string)> FollowAsync(Uri url)
        {
            using var http = new HttpClient();
            if (Before is not null)
            {
                await Before(http, url);
            }

            using var response = await http.GetAsync(url);
            return (response.StatusCode, await response.Content.ReadAsStringAsync());
        }
    }
}
