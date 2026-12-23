using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Api;

/// <summary>What the browser brought back: a <paramref name="Code"/>, or the OAuth <paramref name="Error"/>.</summary>
internal sealed record CallbackOutcome(string? Code, string? Error);

/// <summary>The request line and the headers of one HTTP/1.x request.</summary>
internal sealed record HttpRequestHead(string Method, string Target, IReadOnlyList<(string Name, string Value)> Headers)
{
    private static readonly UTF8Encoding StrictUtf8 = new(false, throwOnInvalidBytes: true);

    internal IEnumerable<string> Values(string name) =>
        Headers.Where(header => header.Name.Equals(name, StringComparison.OrdinalIgnoreCase)).Select(header => header.Value);

    /// <summary>Everything before the first blank line; <c>null</c> while it has not arrived, or when it is malformed.</summary>
    internal static HttpRequestHead? Parse(ReadOnlySpan<byte> bytes)
    {
        var end = bytes.IndexOf("\r\n\r\n"u8);
        if (end < 0)
        {
            return null;
        }

        string text;
        try
        {
            text = StrictUtf8.GetString(bytes[..end]);
        }
        catch (DecoderFallbackException)
        {
            return null;
        }

        var lines = text.Split("\r\n");
        if (lines[0].Split(' ') is not [var method, var target, var version] || !version.StartsWith("HTTP/1.", StringComparison.Ordinal))
        {
            return null;
        }

        List<(string, string)> headers = [];
        foreach (var line in lines.Skip(1))
        {
            var colon = line.IndexOf(':', StringComparison.Ordinal);
            if (colon < 0 || line[..colon].Trim() is not { Length: > 0 } name)
            {
                return null;
            }

            headers.Add((name, line[(colon + 1)..].Trim()));
        }

        return new HttpRequestHead(method, target, headers);
    }
}

/// <summary>
/// The checks of <c>GET /oauth/callback</c> for one attempt, free of sockets. The browser carries no credential: the
/// attempt's <c>state</c>, compared in constant time, is the only proof that a request belongs to this sign-in.
/// </summary>
internal sealed class CallbackValidator(string expectedHost, string state)
{
    /// <summary>The outcome to accept, or the HTTP status to refuse with.</summary>
    internal (CallbackOutcome? Outcome, int Status) Check(HttpRequestHead head, bool accepting)
    {
        var target = head.Target.Split('?', 2);
        if (!head.Target.StartsWith('/') || head.Target.Contains('#', StringComparison.Ordinal))
        {
            return (null, 400);
        }

        if (target[0] != CoperaOAuth.CallbackPath)
        {
            return (null, 404);
        }

        if (head.Values("Host").ToList() is not [var host] || !host.Equals(expectedHost, StringComparison.OrdinalIgnoreCase))
        {
            return (null, 400);
        }

        if (head.Method != "GET")
        {
            return (null, 405);
        }

        var query = (target.Length == 2 ? target[1] : "").Split('&').Select(pair => pair.Split('=', 2))
            .ToLookup(pair => Uri.UnescapeDataString(pair[0]), pair => pair.Length == 2 ? Uri.UnescapeDataString(pair[1]) : "");
        if (query["state"].ToList() is not [var given]
            || !CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(given), Encoding.UTF8.GetBytes(state)))
        {
            return (null, 400);
        }

        CallbackOutcome? outcome = (query["code"].ToList(), query["error"].ToList()) switch
        {
            ([{ Length: > 0 } code], []) => new CallbackOutcome(code, null),
            ([], [var error]) => new CallbackOutcome(null, error),
            _ => null,
        };
        return outcome is null ? (null, 400) : accepting ? (outcome, 200) : (null, 410);
    }
}
