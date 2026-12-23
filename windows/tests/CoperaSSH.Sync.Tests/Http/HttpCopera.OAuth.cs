using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using CoperaSSH.Api;
using CoperaSSH.Crypto;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.WebUtilities;
using Microsoft.Extensions.Primitives;
using JsonObject = System.Text.Json.Nodes.JsonObject;

namespace CoperaSSH.Sync.Tests;

// OAuth (docs/api.md, "Sign-in"): the consent page answers at once for the person named in a header, which only the test
// browser sends. Refresh tokens rotate, and an old one ends the sign-in.
internal sealed partial class HttpCopera
{
    internal const string PersonHeader = "X-Fixture-Person";

    private readonly Lock _oauth = new();
    private readonly Dictionary<string, (string Email, string RedirectUri, string Challenge)> _codes = [];
    private readonly List<SignIn> _signIns = [];

    /// <summary>Refreshes that gave new tokens.</summary>
    internal int Refreshes { get; private set; }

    /// <summary>Old refresh tokens that were presented again: a bug of the client, always.</summary>
    internal int Replays { get; private set; }

    /// <summary>Every access token stops working now, and the server ends the streams, as it does when they expire.</summary>
    internal void ExpireAccessTokens()
    {
        lock (_oauth)
        {
            foreach (var signIn in _signIns)
            {
                signIn.AccessTokens.Clear();
            }
        }

        DropStreams();
    }

    private static string NewToken() => Base64Url.Encode(RandomNumberGenerator.GetBytes(32));

    /// <summary>The grant behind the bearer.</summary>
    private string Authorize(HttpContext context)
    {
        var header = context.Request.Headers.Authorization.ToString();
        lock (_oauth)
        {
            return _signIns.Find(signIn => signIn.AccessTokens.Any(token => header == $"Bearer {token}"))?.Grant
                ?? throw new ApiClientException(ApiClientError.NotSignedIn);
        }
    }

    private async Task AnswerOAuthAsync(HttpContext context, string name)
    {
        if (name == "GET /oauth/authorize")
        {
            context.Response.Redirect(Authorize(context.Request.Query, context.Request.Headers[PersonHeader].Single()!));
            return;
        }

        if (context.Request.ContentType?.StartsWith("application/x-www-form-urlencoded", StringComparison.Ordinal) != true)
        {
            throw Violation($"{name}: Content-Type is {context.Request.ContentType}");
        }

        var form = await context.Request.ReadFormAsync();
        var isRefresh = form["grant_type"] == "refresh_token";
        CheckForm(name, form, name == "POST /oauth/revoke" ? ["token"]
            : isRefresh ? ["grant_type", "refresh_token", "client_id"]
            : ["grant_type", "code", "redirect_uri", "code_verifier", "client_id", "resource"]);
        JsonObject? tokens;
        lock (Server.Gate)
        {
            lock (_oauth)
            {
                if (name == "POST /oauth/revoke")
                {
                    if (_signIns.Find(signIn => signIn.RefreshToken == form["token"]) is { } signIn)
                    {
                        End(signIn);
                    }

                    return;
                }

                tokens = isRefresh ? Refresh(form["refresh_token"]!) : Exchange(form);
            }
        }

        await WriteAsync(
            context, tokens is null ? 400 : 200, Encoding.UTF8.GetBytes(tokens?.ToJsonString() ?? """{"message":"invalid grant"}"""));
    }

    private string Authorize(IQueryCollection query, string email)
    {
        CheckForm("GET /oauth/authorize", query, [
            "response_type", "client_id", "redirect_uri", "state", "code_challenge", "code_challenge_method", "resource", "scope"]);
        if (query["response_type"] != "code" || query["client_id"] != "copera-ssh" || query["code_challenge_method"] != "S256"
            || query["resource"] != Origin + "/ssh" || query["scope"] != "access_ssh"
            || Base64Url.Decode(query["state"]!) is not { Length: 32 } || Base64Url.Decode(query["code_challenge"]!) is not { Length: 32 })
        {
            throw Violation("GET /oauth/authorize: a value the documents do not have");
        }

        var code = NewToken();
        lock (_oauth)
        {
            _codes[code] = (email, query["redirect_uri"]!, query["code_challenge"]!);
        }

        return QueryHelpers.AddQueryString(query["redirect_uri"]!, new Dictionary<string, string?> { ["code"] = code, ["state"] = query["state"] });
    }

    private JsonObject? Exchange(IFormCollection form)
    {
        if (form["grant_type"] != "authorization_code" || form["client_id"] != "copera-ssh" || form["resource"] != Origin + "/ssh"
            || !_codes.Remove(form["code"]!, out var code) || form["redirect_uri"] != code.RedirectUri
            || Base64Url.Encode(SHA256.HashData(Encoding.ASCII.GetBytes(form["code_verifier"]!))) != code.Challenge)
        {
            Violations.Enqueue("POST /oauth/token: the exchange does not match the authorization");
            return null;
        }

        var signIn = new SignIn(Server.IssueGrant(code.Email).AccessToken);
        _signIns.Add(signIn);
        return NewPair(signIn);
    }

    private JsonObject? Refresh(string refreshToken)
    {
        if (_signIns.Find(signIn => signIn.RefreshToken == refreshToken) is { } current && Server.IsLive(current.Grant))
        {
            Refreshes++;
            current.UsedRefreshTokens.Add(refreshToken);
            return NewPair(current);
        }

        if (_signIns.Find(signIn => signIn.UsedRefreshTokens.Contains(refreshToken)) is { } replayed)
        {
            Replays++;
            End(replayed);
        }

        return null;
    }

    private JsonObject NewPair(SignIn signIn)
    {
        var accessToken = NewToken();
        signIn.AccessTokens.Add(accessToken);
        signIn.RefreshToken = NewToken();
        return new JsonObject
        {
            ["access_token"] = accessToken,
            ["token_type"] = "Bearer",
            ["expires_in"] = 3600,
            ["refresh_token"] = signIn.RefreshToken,
            ["scope"] = "access_ssh",
            ["resource"] = Origin + "/ssh",
        };
    }

    private void End(SignIn signIn)
    {
        Server.EndGrant(signIn.Grant);
        _signIns.Remove(signIn);
    }

    private void CheckForm(string name, IEnumerable<KeyValuePair<string, StringValues>> sent, string[] documented)
    {
        if (!sent.Select(pair => pair.Key).Order().SequenceEqual(documented.Order()))
        {
            throw Violation($"{name}: {string.Join(", ", sent.Select(pair => pair.Key))}");
        }
    }

    /// <summary>One OAuth grant: a refresh-token family.</summary>
    private sealed class SignIn(string grant)
    {
        internal string Grant { get; } = grant;

        internal List<string> AccessTokens { get; } = [];

        internal string RefreshToken { get; set; } = "";

        internal HashSet<string> UsedRefreshTokens { get; } = [];
    }
}
