namespace CoperaSSH.Api;

// "Sign in with Copera" (docs/api.md): the system browser, a loopback redirect, PKCE S256 and a code exchange.
public sealed partial class ApiClient
{
    /// <summary>How long one attempt waits for the browser.</summary>
    private static readonly TimeSpan SignInTimeout = TimeSpan.FromMinutes(10);

    /// <summary>Signing out must not hang on a dead network.</summary>
    private static readonly TimeSpan SignOutTimeout = TimeSpan.FromSeconds(10);

    public async Task<CoperaAccount?> SignInAsync(
        IBrowserLauncher browser, TimeSpan? timeout = null, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(browser);
        if (_configuration.Origin is null)
        {
            throw new ApiClientException(ApiClientError.NotConfigured);
        }

        var verifier = CoperaOAuth.RandomToken();
        var state = CoperaOAuth.RandomToken();
        using var server = LoopbackServer.Start(state);
        if (!await browser.OpenAsync(_oauth.AuthorizeUrl(server.RedirectUri, state, CoperaOAuth.Challenge(verifier))))
        {
            throw new SignInException(SignInError.BrowserUnavailable);
        }

        using var callback = await WaitForCallbackAsync(server, timeout ?? SignInTimeout, cancellationToken);
        if (callback.Outcome.Code is not { } code)
        {
            await callback.ReplyAsync(CallbackPage.Denied);
            throw new SignInException(SignInError.Denied, callback.Outcome.Error);
        }

        CoperaGrant grant;
        try
        {
            grant = await _oauth.ExchangeAsync(code, verifier, server.RedirectUri, cancellationToken);
            _tokens.Replace(grant.Tokens);
        }
        catch
        {
            await callback.ReplyAsync(CallbackPage.Failed);
            throw;
        }

        await callback.ReplyAsync(CallbackPage.SignedIn);
        return grant.Account;
    }

    public void AdoptTokens(string accessToken, string refreshToken, TimeSpan? lifetime = null) =>
        _tokens.Replace(new AuthTokens(accessToken, refreshToken, _time.GetUtcNow() + (lifetime ?? TimeSpan.FromHours(1))));

    public async Task SignOutAsync(CancellationToken cancellationToken = default)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        deadline.CancelAfter(SignOutTimeout);
        try
        {
            await BestEffortAsync(async () =>
            {
                if (_tokens.Current is not null)
                {
                    await SendAsync(new Call(HttpMethod.Delete, "devices/current"), deadline.Token);
                }
            });
            await BestEffortAsync(async () =>
            {
                if (_tokens.Current is { } tokens)
                {
                    await _oauth.RevokeAsync(tokens.RefreshToken, deadline.Token);
                }
            });
        }
        finally
        {
            _tokens.Clear();
        }
    }

    private static async Task<LoopbackCallback> WaitForCallbackAsync(
        LoopbackServer server, TimeSpan timeout, CancellationToken cancellationToken)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        deadline.CancelAfter(timeout);
        try
        {
            return await server.CallbackAsync(deadline.Token);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw new SignInException(SignInError.TimedOut);
        }
    }

    private static async Task BestEffortAsync(Func<Task> call)
    {
        try
        {
            await call();
        }
        catch (Exception)
        {
            // Offline, already signed out on the server, or tokens that cannot be read: the local sign-out goes on.
        }
    }
}
