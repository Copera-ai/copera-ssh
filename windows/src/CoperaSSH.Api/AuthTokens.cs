namespace CoperaSSH.Api;

/// <summary>One Copera grant: a 1 h access token and a refresh token that changes on every use. Never log it.</summary>
/// <param name="AccessToken">Sent as the bearer.</param>
/// <param name="RefreshToken">Single use.</param>
/// <param name="ExpiresAt">When the access token stops working.</param>
public sealed record AuthTokens(string AccessToken, string RefreshToken, DateTimeOffset ExpiresAt)
{
    public override string ToString() => $"AuthTokens(expires {ExpiresAt:O}, redacted)";
}

/// <summary>
/// Keeps the grant. Safe to call from any thread. <see cref="Save"/> must be durable when it returns: a refreshed token is
/// used only after that.
/// </summary>
public interface ITokenStore
{
    /// <summary><c>null</c> when signed out. Tokens that exist but cannot be read are an exception, never <c>null</c>.</summary>
    AuthTokens? Load();

    void Save(AuthTokens tokens);

    void Clear();
}

/// <summary>Process-local token store for tests and previews.</summary>
public sealed class InMemoryTokenStore(AuthTokens? tokens = null) : ITokenStore
{
    private volatile AuthTokens? _tokens = tokens;

    public AuthTokens? Load() => _tokens;

    public void Save(AuthTokens tokens) => _tokens = tokens;

    public void Clear() => _tokens = null;
}
