using System.Net;
using System.Net.Http.Headers;
using System.Text.Json;

namespace CoperaSSH.Api;

/// <summary>
/// The client of the Copera SSH API. It adds the bearer, renews it ahead of time and once more on a 401, then retries once.
/// A 429 or a 503 comes through with <see cref="ApiException.RetryAfter"/>: when to try again is the caller's decision.
/// Nothing here logs.
/// </summary>
public sealed partial class ApiClient : ISyncApi, IDisposable
{
    private static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(60);

    private readonly ApiConfiguration _configuration;
    private readonly HttpClient _http;
    private readonly CoperaOAuth _oauth;
    private readonly TokenRefresher _tokens;
    private readonly EventTiming _timing;
    private readonly TimeProvider _time;

    public ApiClient(ApiConfiguration configuration, ITokenStore tokenStore)
        : this(configuration, tokenStore, CreateHandler(), new EventTiming(), TimeProvider.System)
    {
    }

    internal ApiClient(
        ApiConfiguration configuration, ITokenStore tokenStore, HttpMessageHandler handler, EventTiming timing, TimeProvider time)
    {
        _configuration = configuration;
        // The event stream has no end, so deadlines are per request.
        _http = new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan };
        _timing = timing;
        _time = time;
        _oauth = new CoperaOAuth(configuration, _http, time);
        _tokens = new TokenRefresher(tokenStore, _oauth, time, () => SignedOut?.Invoke(this, EventArgs.Empty));
    }

    public event EventHandler? SignedOut;

    public bool IsSignedIn => _tokens.Current is not null;

    internal TokenRefresher Tokens => _tokens;

    public void Dispose() => _http.Dispose();

    /// <summary>A redirect is never followed: it could carry the bearer or a proof somewhere else.</summary>
    internal static SocketsHttpHandler CreateHandler() => new()
    {
        AllowAutoRedirect = false,
        UseCookies = false,
        AutomaticDecompression = DecompressionMethods.All,
        PooledConnectionLifetime = TimeSpan.FromMinutes(5),
    };

    private Task<T> GetAsync<T>(string path, CancellationToken cancellationToken) =>
        SendAsync<T>(new Call(HttpMethod.Get, path), cancellationToken);

    private async Task<IReadOnlyList<T>> GetListAsync<T>(string path, CancellationToken cancellationToken) =>
        (await GetAsync<ItemList<T>>(path, cancellationToken)).Items;

    private Task<T> PostAsync<T>(string path, CancellationToken cancellationToken) =>
        SendAsync<T>(new Call(HttpMethod.Post, path), cancellationToken);

    private async Task<T> SendAsync<T>(Call call, CancellationToken cancellationToken)
    {
        var body = await SendAsync(call, cancellationToken);
        try
        {
            return ApiJson.Decode<T>(body);
        }
        catch (JsonException exception)
        {
            // The exception names the field, never its value.
            throw new ApiClientException(ApiClientError.InvalidResponse, $"{call.Method} {call.Path}: {exception.Path}", exception);
        }
    }

    private async Task<byte[]> SendAsync(Call call, CancellationToken cancellationToken)
    {
        var url = _configuration.ApiUrl(call.Path);
        var tokens = await _tokens.GetValidAsync(cancellationToken);
        try
        {
            return await SendOnceAsync(call, url, tokens, cancellationToken);
        }
        catch (ApiException exception) when (exception.Status == (int)HttpStatusCode.Unauthorized)
        {
            tokens = await _tokens.RefreshAsync(tokens.AccessToken, cancellationToken);
            return await SendOnceAsync(call, url, tokens, cancellationToken);
        }
    }

    private async Task<byte[]> SendOnceAsync(Call call, Uri url, AuthTokens tokens, CancellationToken cancellationToken)
    {
        using var request = NewRequest(call.Method, url, tokens, "application/json");
        if (call.Proof is not null)
        {
            request.Headers.Add("X-Key-Proof", call.Proof);
        }

        if (call.Body is not null)
        {
            request.Content = new ByteArrayContent(call.Body) { Headers = { ContentType = new MediaTypeHeaderValue("application/json") } };
        }

        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        deadline.CancelAfter(RequestTimeout);
        try
        {
            using var response = await _http.SendAsync(request, deadline.Token);
            var body = await response.Content.ReadAsByteArrayAsync(deadline.Token);
            return response.IsSuccessStatusCode
                ? body
                : throw ApiException.From(response.StatusCode, body, ApiException.ParseRetryAfter(response.Headers, _time.GetUtcNow()));
        }
        catch (Exception exception) when (!cancellationToken.IsCancellationRequested
            && exception is HttpRequestException or IOException or OperationCanceledException)
        {
            throw new ApiClientException(ApiClientError.Transport, $"{call.Method} {call.Path}", exception);
        }
    }

    private static HttpRequestMessage NewRequest(HttpMethod method, Uri url, AuthTokens tokens, string accept)
    {
        var request = new HttpRequestMessage(method, url);
        request.Headers.Accept.ParseAdd(accept);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", tokens.AccessToken);
        return request;
    }

    /// <summary>One call, kept as bytes so it can be sent twice.</summary>
    /// <param name="method">HTTP method.</param>
    /// <param name="path">Relative, with escaped segments and query.</param>
    private sealed class Call(HttpMethod method, string path)
    {
        internal HttpMethod Method { get; } = method;

        internal string Path { get; } = path;

        internal byte[]? Body { get; private init; }

        /// <summary><c>X-Key-Proof</c>, on ✱ routes only.</summary>
        internal string? Proof { get; init; }

        internal static Call Json<T>(HttpMethod method, string path, T body, string? proof = null) =>
            new(method, path) { Body = ApiJson.Encode(body), Proof = proof };

        /// <summary>A body with one text field. Not an overload of <c>Json</c>: C# would take the value for the proof.</summary>
        internal static Call Field(HttpMethod method, string path, string field, string value, string? proof = null) =>
            Json(method, path, new Dictionary<string, string> { [field] = value }, proof);
    }
}
