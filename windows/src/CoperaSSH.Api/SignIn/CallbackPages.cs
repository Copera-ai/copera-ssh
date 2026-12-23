using System.Net;
using System.Security.Cryptography;
using System.Text;
using CoperaSSH.Core;

namespace CoperaSSH.Api;

/// <summary>How a sign-in attempt ended: the page the browser shows.</summary>
internal enum CallbackPage
{
    SignedIn,
    Denied,
    Failed,
}

/// <summary>
/// The raw answers of the loopback listener. Pages are static (nothing from the request), complete in themselves (no remote
/// assets) and locked down by their CSP, which allows one script by its hash.
/// </summary>
internal static class CallbackPages
{
    /// <summary>Takes the code and the state out of the address bar, and so out of the tab's history entry.</summary>
    private const string Script = "history.replaceState(null,'',location.pathname)";

    private static readonly string ScriptHash = Convert.ToBase64String(SHA256.HashData(Encoding.UTF8.GetBytes(Script)));

    internal static byte[] Empty(int status) => Encoding.ASCII.GetBytes(string.Join("\r\n",
    [
        $"HTTP/1.1 {status} {Reason(status)}",
        "Content-Length: 0",
        "Cache-Control: no-store",
        "Connection: close",
        .. status == 405 ? (string[])["Allow: GET"] : [],
        "\r\n",
    ]));

    internal static byte[] Render(CallbackPage page, string? appName = null)
    {
        var name = WebUtility.HtmlEncode(appName ?? AppBrand.Name);
        var (title, message) = page switch
        {
            CallbackPage.SignedIn => ("Signed in", $"You are signed in to {name}. You can close this tab and return to the app."),
            CallbackPage.Denied => ("Sign-in cancelled", $"Sign-in was cancelled. You can close this tab and try again in {name}."),
            _ => ("Sign-in failed", $"Sign-in failed. Close this tab and try again in {name}."),
        };
        var body = Encoding.UTF8.GetBytes(
            $"""<!doctype html><html lang="en"><head><meta charset="utf-8"><title>{title} – {name}</title><script>{Script}</script>"""
            + "<style>body{font:16px 'Segoe UI Variable Text','Segoe UI',system-ui,sans-serif;margin:4em auto;max-width:32em;padding:0 1em}</style>"
            + $"</head><body><h1>{title}</h1><p>{message}</p></body></html>");
        var head = string.Join("\r\n",
        [
            "HTTP/1.1 200 OK",
            "Content-Type: text/html; charset=utf-8",
            $"Content-Length: {body.Length}",
            "Cache-Control: no-store",
            $"Content-Security-Policy: default-src 'none'; script-src 'sha256-{ScriptHash}'; style-src 'unsafe-inline'; frame-ancestors 'none'",
            "Referrer-Policy: no-referrer",
            "X-Content-Type-Options: nosniff",
            "Connection: close",
            "\r\n",
        ]);
        return [.. Encoding.ASCII.GetBytes(head), .. body];
    }

    private static string Reason(int status) => status switch
    {
        404 => "Not Found",
        405 => "Method Not Allowed",
        410 => "Gone",
        431 => "Request Header Fields Too Large",
        _ => "Bad Request",
    };
}
