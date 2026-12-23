using System.Net;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace CoperaSSH.Smoke;

/// <summary>
/// Watches the calls of a client. It keeps the method, the path without its ids, the status and the error code: never a query, a
/// header, a body or the server's text.
/// </summary>
internal sealed partial class CallLog(HttpMessageHandler inner, Action<string> onRefused) : DelegatingHandler(inner)
{
    private const int ShortestId = 20;

    private int _calls;

    internal int Calls => _calls;

    /// <summary>The server accepted the event stream.</summary>
    internal bool HasEventStream { get; private set; }

    /// <summary>`/public/v1/ssh/vaults/…/items/…` → `/public/v1/ssh/vaults/:id/items/:id`.</summary>
    internal static string RouteOf(Uri url) =>
        string.Join('/', url.AbsolutePath.Split('/').Select(segment => segment.Length >= ShortestId ? ":id" : segment));

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        Interlocked.Increment(ref _calls);
        var route = $"{request.Method} {RouteOf(request.RequestUri!)}";
        HttpResponseMessage response;
        try
        {
            response = await base.SendAsync(request, cancellationToken);
        }
        catch (HttpRequestException exception)
        {
            onRefused($"{route}: no answer ({exception.HttpRequestError})");
            throw;
        }

        if (response.StatusCode == HttpStatusCode.OK && route.EndsWith("/events", StringComparison.Ordinal))
        {
            HasEventStream = true;
        }
        else if (!response.IsSuccessStatusCode)
        {
            await response.Content.LoadIntoBufferAsync(cancellationToken);
            onRefused($"{route}: {(int)response.StatusCode} {CodeIn(await response.Content.ReadAsByteArrayAsync(cancellationToken))}");
        }

        return response;
    }

    private static string CodeIn(byte[] body)
    {
        try
        {
            using var json = JsonDocument.Parse(body);
            return json.RootElement.ValueKind == JsonValueKind.Object && json.RootElement.TryGetProperty("code", out var code)
                && code.ValueKind == JsonValueKind.String && Code().IsMatch(code.GetString()!)
                ? code.GetString()!
                : "without a code";
        }
        catch (JsonException)
        {
            return "without a code";
        }
    }

    [GeneratedRegex(@"\A[A-Z_]{1,40}\z")]
    private static partial Regex Code();
}
