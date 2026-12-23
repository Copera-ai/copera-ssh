using System.Collections.Concurrent;
using System.Net;
using System.Text;
using System.Text.Json;

namespace CoperaSSH.Api.Tests;

/// <summary>One request as the server saw it.</summary>
internal sealed record SeenRequest(string Method, Uri Url, string? Bearer, string? Proof, string? Accept, string? ContentType, string Body)
{
    /// <summary>Without the API prefix: <c>/session</c>, <c>/oauth/token</c>.</summary>
    internal string Path => Url.AbsolutePath.Replace("/public/v1/ssh", "", StringComparison.Ordinal);

    internal JsonElement Json => JsonSerializer.Deserialize<JsonElement>(Body);

    internal Dictionary<string, string> Form => Fields(Body);

    internal Dictionary<string, string> Query => Fields(Url.Query.TrimStart('?'));

    private static Dictionary<string, string> Fields(string text) => text.Split('&', StringSplitOptions.RemoveEmptyEntries)
        .Select(pair => pair.Split('=')).ToDictionary(pair => pair[0], pair => Uri.UnescapeDataString(pair[1]));
}

/// <summary>Answers the client from a function, without a network, and records what it was asked.</summary>
internal sealed class FakeCopera(Func<SeenRequest, Task<HttpResponseMessage>> answer) : HttpMessageHandler
{
    internal const string Origin = "https://copera.test";

    internal const string Session =
        """{"userId":"0123456789abcdef01234567","workspaceId":"0123456789abcdef01234568","workspaceName":"Acme","name":"A","email":"a@example.test","hasKeys":false,"deviceId":null}""";

    private readonly ConcurrentQueue<SeenRequest> _requests = [];

    internal FakeCopera(Func<SeenRequest, HttpResponseMessage> answer)
        : this(request => Task.FromResult(answer(request)))
    {
    }

    internal IReadOnlyList<SeenRequest> Requests => [.. _requests];

    internal IReadOnlyList<SeenRequest> To(string path) => [.. _requests.Where(request => request.Path == path)];

    internal ApiClient Client(ITokenStore store, TimeProvider? time = null, EventTiming? timing = null) =>
        new(new ApiConfiguration(Origin), store, this, timing ?? Fast, time ?? TimeProvider.System);

    internal static EventTiming Fast { get; } = new()
    {
        InitialBackoff = TimeSpan.FromMilliseconds(10),
        MaxBackoff = TimeSpan.FromMilliseconds(40),
        Jitter = 0,
        IdleTimeout = TimeSpan.FromSeconds(5),
    };

    internal static AuthTokens Tokens(string access = "a1", string refresh = "r1", DateTimeOffset? expiresAt = null) =>
        new(access, refresh, expiresAt ?? DateTimeOffset.UtcNow.AddHours(1));

    internal static HttpResponseMessage Json(string body, HttpStatusCode status = HttpStatusCode.OK) =>
        new(status) { Content = new StringContent(body, Encoding.UTF8, "application/json") };

    internal static HttpResponseMessage Error(int status, string code, string extra = "") =>
        Json($$"""{"message":"m","code":"{{code}}"{{extra}}}""", (HttpStatusCode)status);

    internal static HttpResponseMessage NewTokens(string access = "a2", string refresh = "r2") => Json(
        $$"""{"access_token":"{{access}}","refresh_token":"{{refresh}}","expires_in":3600,"token_type":"Bearer","scope":"access_ssh"}""");

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var seen = new SeenRequest(
            request.Method.Method, request.RequestUri!, request.Headers.Authorization?.Parameter,
            request.Headers.TryGetValues("X-Key-Proof", out var proof) ? proof.Single() : null, request.Headers.Accept.ToString(),
            request.Content?.Headers.ContentType?.MediaType,
            request.Content is null ? "" : await request.Content.ReadAsStringAsync(cancellationToken));
        _requests.Enqueue(seen);
        return await answer(seen).WaitAsync(cancellationToken);
    }
}

/// <summary>A clock that stands still.</summary>
internal sealed class FixedTime(DateTimeOffset now) : TimeProvider
{
    internal static DateTimeOffset Start { get; } = DateTimeOffset.FromUnixTimeSeconds(1_000_000);

    public override DateTimeOffset GetUtcNow() => now;
}

/// <summary>Records what is saved, and can fail to save or to load.</summary>
internal sealed class RecordingTokenStore(AuthTokens? tokens) : ITokenStore
{
    private readonly InMemoryTokenStore _inner = new(tokens);
    private bool _failLoads;

    internal ConcurrentQueue<AuthTokens> Saves { get; } = [];

    internal bool FailSaves { get; init; }

    internal bool FailLoads { get => Volatile.Read(ref _failLoads); set => Volatile.Write(ref _failLoads, value); }

    public AuthTokens? Load() => FailLoads ? throw new InvalidOperationException("the token file is in use") : _inner.Load();

    public void Save(AuthTokens tokens)
    {
        if (FailSaves)
        {
            throw new IOException("disk full");
        }

        Saves.Enqueue(tokens);
        _inner.Save(tokens);
    }

    public void Clear() => _inner.Clear();
}
