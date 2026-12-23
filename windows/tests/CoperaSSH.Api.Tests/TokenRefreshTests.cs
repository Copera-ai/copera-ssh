using static CoperaSSH.Api.Tests.FakeCopera;

namespace CoperaSSH.Api.Tests;

public class TokenRefreshTests
{
    [Fact]
    public async Task A_401_refreshes_once_and_retries_with_the_new_token()
    {
        using var server = Rotating();
        var store = new InMemoryTokenStore(Tokens(expiresAt: FixedTime.Start.AddSeconds(3000)));
        using var client = server.Client(store, new FixedTime(FixedTime.Start));
        Assert.Equal("Acme", (await client.GetSessionAsync()).WorkspaceName);
        var refresh = Assert.Single(server.To("/oauth/token"));
        Assert.Null(refresh.Bearer);
        Assert.Equal("application/x-www-form-urlencoded", refresh.ContentType);
        Assert.Equal(
            new Dictionary<string, string> { ["grant_type"] = "refresh_token", ["refresh_token"] = "r1", ["client_id"] = "copera-ssh" },
            refresh.Form);
        Assert.Equal(["a1", "a2"], server.To("/session").Select(request => request.Bearer));
        Assert.Equal(Tokens("a2", "r2", FixedTime.Start.AddHours(1)), store.Load());
    }

    [Theory]
    [InlineData(59, 1)]
    [InlineData(61, 0)]
    public async Task Tokens_are_renewed_a_minute_before_they_expire(int secondsLeft, int refreshes)
    {
        using var server = new FakeCopera(request => request.Path == "/oauth/token" ? NewTokens() : Json(Session));
        var store = new InMemoryTokenStore(Tokens(expiresAt: FixedTime.Start.AddSeconds(secondsLeft)));
        using var client = server.Client(store, new FixedTime(FixedTime.Start));
        await client.GetSessionAsync();
        Assert.Equal(refreshes, server.To("/oauth/token").Count);
        Assert.Equal(refreshes == 1 ? "a2" : "a1", Assert.Single(server.To("/session")).Bearer);
    }

    [Fact]
    public async Task Calls_at_the_same_time_share_one_refresh()
    {
        using var server = Rotating(TimeSpan.FromMilliseconds(50));
        using var client = server.Client(new InMemoryTokenStore(Tokens()));
        await Task.WhenAll(Enumerable.Range(0, 20).Select(_ => client.GetSessionAsync()));
        // A second one would replay r1 and end the sign-in.
        Assert.Equal("r1", Assert.Single(server.To("/oauth/token")).Form["refresh_token"]);
    }

    [Fact]
    public async Task Cancelling_the_call_that_started_a_refresh_does_not_lose_the_new_token()
    {
        var answer = new TaskCompletionSource();
        using var server = new FakeCopera(async request =>
        {
            if (request.Path != "/oauth/token")
            {
                return request.Bearer == "a2" ? Json(Session) : Error(401, "UNAUTHORIZED");
            }

            await answer.Task;
            return NewTokens();
        });
        var store = new InMemoryTokenStore(Tokens());
        using var client = server.Client(store);
        using var cancel = new CancellationTokenSource();
        var first = client.GetSessionAsync(cancel.Token);
        await Eventually(() => server.To("/oauth/token").Count == 1);
        await cancel.CancelAsync();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => first);
        var second = client.GetSessionAsync();
        answer.SetResult();
        await second;
        Assert.Equal("r2", store.Load()!.RefreshToken);
        Assert.Single(server.To("/oauth/token"));
    }

    [Fact]
    public async Task The_new_pair_is_saved_before_it_is_used()
    {
        var store = new RecordingTokenStore(Tokens());
        string? savedWhenUsed = null;
        using var server = new FakeCopera(request =>
        {
            if (request.Path == "/oauth/token")
            {
                return NewTokens();
            }

            if (request.Bearer != "a2")
            {
                return Error(401, "UNAUTHORIZED");
            }

            savedWhenUsed = store.Saves.LastOrDefault()?.AccessToken;
            return Json(Session);
        });
        using var client = server.Client(store);
        await client.GetSessionAsync();
        Assert.Equal("a2", savedWhenUsed);
    }

    [Fact]
    public async Task A_pair_that_could_not_be_saved_is_never_used()
    {
        using var server = Rotating();
        using var client = server.Client(new RecordingTokenStore(Tokens()) { FailSaves = true });
        await Assert.ThrowsAsync<IOException>(() => client.GetSessionAsync());
        Assert.Equal(["a1"], server.To("/session").Select(request => request.Bearer));
    }

    [Theory]
    [InlineData(400)]
    [InlineData(401)]
    [InlineData(403)]
    public async Task A_refused_refresh_signs_out(int status)
    {
        using var server = new FakeCopera(request =>
            request.Path == "/oauth/token" ? Error(status, "INVALID_GRANT") : Error(401, "UNAUTHORIZED"));
        var store = new InMemoryTokenStore(Tokens());
        using var client = server.Client(store);
        var signedOut = 0;
        client.SignedOut += (_, _) => signedOut++;
        for (var attempt = 0; attempt < 2; attempt++)
        {
            var exception = await Assert.ThrowsAsync<ApiClientException>(() => client.GetVaultsAsync());
            Assert.Equal(ApiClientError.NotSignedIn, exception.Error);
        }

        Assert.Equal(1, signedOut);
        Assert.False(client.IsSignedIn);
        Assert.Single(server.To("/oauth/token"));
    }

    [Theory]
    [InlineData(408)]
    [InlineData(429)]
    [InlineData(503)]
    public async Task A_temporary_refresh_failure_keeps_the_tokens(int status)
    {
        using var server = new FakeCopera(request =>
            request.Path == "/oauth/token" ? Error(status, "BUSY") : Error(401, "UNAUTHORIZED"));
        var store = new InMemoryTokenStore(Tokens());
        using var client = server.Client(store);
        client.SignedOut += (_, _) => Assert.Fail("signed out");
        var exception = await Assert.ThrowsAsync<SignInException>(() => client.GetVaultsAsync());
        Assert.Equal((SignInError.Http, status), (exception.Error, exception.Status));
        Assert.Equal("r1", store.Load()!.RefreshToken);
    }

    [Theory]
    [InlineData(200)]
    [InlineData(400)]
    public async Task A_new_sign_in_during_a_refresh_stays(int status)
    {
        var store = new InMemoryTokenStore(Tokens());
        using var server = new FakeCopera(_ =>
        {
            store.Save(Tokens("n1", "nr1"));
            return status == 200 ? NewTokens() : Error(status, "INVALID_GRANT");
        });
        using var client = server.Client(store);
        client.SignedOut += (_, _) => Assert.Fail("signed out");
        await Assert.ThrowsAsync<ApiClientException>(() => client.Tokens.RefreshAsync("a1", default));
        Assert.Equal("nr1", store.Load()!.RefreshToken);
    }

    [Fact]
    public async Task A_token_someone_else_already_renewed_is_not_renewed_again()
    {
        using var server = Rotating();
        using var client = server.Client(new InMemoryTokenStore(Tokens("a2", "r2")));
        Assert.Equal("a2", (await client.Tokens.RefreshAsync("a1", default)).AccessToken);
        Assert.Empty(server.Requests);
    }

    [Fact]
    public async Task An_answer_that_is_not_a_bearer_token_is_refused()
    {
        using var server = new FakeCopera(request => request.Path == "/oauth/token"
            ? Json("""{"access_token":"a2","refresh_token":"r2","expires_in":3600,"token_type":"mac"}""")
            : Error(401, "UNAUTHORIZED"));
        var store = new InMemoryTokenStore(Tokens());
        using var client = server.Client(store);
        var exception = await Assert.ThrowsAsync<SignInException>(() => client.GetSessionAsync());
        Assert.Equal(SignInError.InvalidResponse, exception.Error);
        Assert.Equal("r1", store.Load()!.RefreshToken);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Signing_out_removes_the_device_revokes_the_token_and_forgets_it(bool offline)
    {
        using var server = new FakeCopera(_ => offline ? throw new HttpRequestException("offline") : Json("{}"));
        var store = new InMemoryTokenStore(Tokens());
        using var client = server.Client(store);
        await client.SignOutAsync();
        Assert.Null(store.Load());
        Assert.Equal(("DELETE", "a1"), (server.To("/devices/current")[0].Method, server.To("/devices/current")[0].Bearer));
        Assert.Equal("r1", Assert.Single(server.To("/oauth/revoke")).Form["token"]);
    }

    [Fact]
    public async Task Signing_out_forgets_tokens_that_cannot_be_read()
    {
        using var server = new FakeCopera(_ => Json("{}"));
        var store = new RecordingTokenStore(Tokens()) { FailLoads = true };
        using var client = server.Client(store);
        await client.SignOutAsync();
        store.FailLoads = false;
        Assert.Null(store.Load());
    }

    [Fact]
    public void Tokens_never_show_up_in_text() => Assert.DoesNotContain("r1", Tokens().ToString(), StringComparison.Ordinal);

    internal static async Task Eventually(Func<bool> condition)
    {
        var deadline = Environment.TickCount64 + 5000;
        while (!condition())
        {
            Assert.True(Environment.TickCount64 < deadline, "timed out");
            await Task.Delay(5);
        }
    }

    /// <summary>Knows only <c>a2</c>, which a refresh hands out.</summary>
    private static FakeCopera Rotating(TimeSpan delay = default) => new(async request =>
    {
        if (request.Path == "/oauth/token")
        {
            await Task.Delay(delay);
            return NewTokens();
        }

        return request.Bearer == "a2" ? Json(Session) : Error(401, "UNAUTHORIZED");
    });
}
