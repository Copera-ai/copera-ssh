namespace CoperaSSH.Api;

/// <summary>
/// Where Copera lives. Everything comes from one origin: OAuth under <c>/oauth/*</c>, the API under
/// <c>/public/v1/ssh</c>, the OAuth resource <c>&lt;origin&gt;/ssh</c>.
/// </summary>
public sealed record ApiConfiguration
{
    /// <summary>Environment override of the origin, for a local Copera. The same name on every platform.</summary>
    public const string EnvironmentVariable = "TERMIO_API_BASE_URL";

    /// <summary>An origin that is not acceptable leaves the client unconfigured: every call then says so.</summary>
    public ApiConfiguration(string? origin) => Origin = Validate(origin);

    public static ApiConfiguration Production { get; } = new("https://api.copera.ai");

    public static ApiConfiguration Development { get; } = new("https://api-dev.copera.ai");

    /// <summary><c>scheme://host[:port]</c>, no trailing slash. <c>null</c> when not configured.</summary>
    public string? Origin { get; }

    /// <summary>The resource indicator the tokens are bound to.</summary>
    internal string? OAuthResource => Origin is null ? null : Origin + "/ssh";

    /// <summary>The environment override when it is set, else <paramref name="fallback"/>.</summary>
    public static ApiConfiguration FromEnvironment(ApiConfiguration fallback)
    {
        ArgumentNullException.ThrowIfNull(fallback);
        var value = Environment.GetEnvironmentVariable(EnvironmentVariable)?.Trim();
        return string.IsNullOrEmpty(value) ? fallback : new ApiConfiguration(value);
    }

    /// <param name="path">Already escaped, without a leading slash.</param>
    internal Uri ApiUrl(string path) => Url("/public/v1/ssh/" + path);

    internal Uri OAuthUrl(string path) => Url("/oauth/" + path);

    private Uri Url(string path) => Origin is null ? throw new ApiClientException(ApiClientError.NotConfigured) : new Uri(Origin + path);

    /// <summary>HTTPS, or plain HTTP to this computer only; no credentials, path, query or fragment.</summary>
    private static string? Validate(string? origin) =>
        Uri.TryCreate(origin, UriKind.Absolute, out var url)
        && url.UserInfo.Length == 0 && url.Query.Length == 0 && url.Fragment.Length == 0 && url.AbsolutePath == "/"
        && (url.Scheme == Uri.UriSchemeHttps
            || (url.Scheme == Uri.UriSchemeHttp && url.Host is "127.0.0.1" or "[::1]" or "localhost"))
            ? url.GetLeftPart(UriPartial.Authority)
            : null;
}
