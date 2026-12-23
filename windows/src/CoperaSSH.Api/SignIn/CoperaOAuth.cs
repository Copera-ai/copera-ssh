using System.Security.Cryptography;
using System.Text;
using CoperaSSH.Crypto;

namespace CoperaSSH.Api;

/// <summary>Who signed in, as Copera reports it with the tokens. Display only: ids come from <c>GET /session</c>.</summary>
public sealed record CoperaAccount(string Name, string Email, string WorkspaceName);

/// <summary>The result of a code exchange or a refresh.</summary>
internal sealed record CoperaGrant(AuthTokens Tokens, CoperaAccount? Account);

/// <summary>
/// Copera OAuth 2.1 for the public client <c>copera-ssh</c> (docs/api.md, "Sign in"): authorization code, PKCE S256,
/// loopback redirect, opaque tokens that rotate. Form bodies; redirects are refused, because the body holds credentials.
/// </summary>
internal sealed class CoperaOAuth(ApiConfiguration configuration, HttpClient http, TimeProvider time)
{
    /// <summary>Registered by Copera, with <see cref="CallbackPath"/> on any loopback port.</summary>
    internal const string ClientId = "copera-ssh";

    internal const string CallbackPath = "/oauth/callback";

    private const string Scope = "access_ssh";

    private static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(30);

    /// <summary>32 random bytes in base64url: the state and the PKCE verifier.</summary>
    internal static string RandomToken() => Base64Url.Encode(RandomNumberGenerator.GetBytes(32));

    internal static string Challenge(string verifier) => Base64Url.Encode(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));

    internal Uri AuthorizeUrl(string redirectUri, string state, string challenge) => configuration.OAuthUrl("authorize?" + Form(
        ("response_type", "code"),
        ("client_id", ClientId),
        ("redirect_uri", redirectUri),
        ("state", state),
        ("code_challenge", challenge),
        ("code_challenge_method", "S256"),
        ("resource", configuration.OAuthResource ?? ""),
        ("scope", Scope)));

    internal async Task<CoperaGrant> ExchangeAsync(string code, string verifier, string redirectUri, CancellationToken cancellationToken)
    {
        var (status, body) = await PostAsync("exchange", "token", cancellationToken,
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectUri),
            ("code_verifier", verifier),
            ("client_id", ClientId),
            ("resource", configuration.OAuthResource ?? ""));
        return IsSuccess(status) ? ParseGrant("exchange", body) : throw new SignInException(SignInError.Http, "exchange", status);
    }

    /// <summary>
    /// The old refresh token is dead once this returns. Copera's answer has no standard error body, so the status decides: any
    /// 4xx ends the sign-in, except 408 and 429, which are temporary.
    /// </summary>
    internal async Task<CoperaGrant> RefreshAsync(string refreshToken, CancellationToken cancellationToken)
    {
        var (status, body) = await PostAsync("refresh", "token", cancellationToken,
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", ClientId));
        return status switch
        {
            >= 200 and < 300 => ParseGrant("refresh", body),
            >= 400 and < 500 and not (408 or 429) => throw new SignInException(SignInError.GrantRevoked, "refresh", status),
            _ => throw new SignInException(SignInError.Http, "refresh", status),
        };
    }

    internal async Task RevokeAsync(string refreshToken, CancellationToken cancellationToken)
    {
        var (status, _) = await PostAsync("revoke", "revoke", cancellationToken, ("token", refreshToken));
        if (!IsSuccess(status))
        {
            throw new SignInException(SignInError.Http, "revoke", status);
        }
    }

    private static bool IsSuccess(int status) => status is >= 200 and < 300;

    private static string Form(params IEnumerable<(string Name, string Value)> fields) =>
        string.Join('&', fields.Select(field => $"{field.Name}={Uri.EscapeDataString(field.Value)}"));

    private async Task<(int Status, byte[] Body)> PostAsync(
        string operation, string path, CancellationToken cancellationToken, params (string Name, string Value)[] form)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, configuration.OAuthUrl(path))
        {
            Content = new StringContent(Form(form), Encoding.ASCII, "application/x-www-form-urlencoded"),
        };
        request.Headers.Accept.ParseAdd("application/json");
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        deadline.CancelAfter(RequestTimeout);
        try
        {
            using var response = await http.SendAsync(request, deadline.Token);
            return ((int)response.StatusCode, await response.Content.ReadAsByteArrayAsync(deadline.Token));
        }
        catch (Exception exception) when (!cancellationToken.IsCancellationRequested
            && exception is HttpRequestException or IOException or OperationCanceledException)
        {
            throw new SignInException(SignInError.Transport, operation, innerException: exception);
        }
    }

    private CoperaGrant ParseGrant(string operation, byte[] body)
    {
        if (ApiJson.TryDecode<TokenResponse>(body) is not { AccessToken.Length: > 0, RefreshToken.Length: > 0, ExpiresIn: > 0 } answer
            || !answer.TokenType.Equals("bearer", StringComparison.OrdinalIgnoreCase))
        {
            throw new SignInException(SignInError.InvalidResponse, operation);
        }

        var tokens = new AuthTokens(answer.AccessToken, answer.RefreshToken, time.GetUtcNow().AddSeconds(answer.ExpiresIn));
        return new CoperaGrant(tokens, answer.Account is { } account ? new CoperaAccount(account.Name, account.Email, account.WorkspaceName) : null);
    }
}
