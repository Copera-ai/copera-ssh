using System.Collections.Concurrent;
using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Channels;
using CoperaSSH.Api;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

namespace CoperaSSH.Sync.Tests;

/// <summary>One request, once it was answered.</summary>
/// <param name="Route">As in the documents: <c>PUT /vaults/:id/items/:itemId</c>.</param>
/// <param name="Status">HTTP status; 0 when the connection was dropped instead.</param>
/// <param name="At">Milliseconds, when it arrived.</param>
internal sealed record HttpCall(string Route, int Status, long At);

/// <summary>
/// A <see cref="FakeServer"/> behind real HTTP on 127.0.0.1, with Copera's OAuth, error answers and event stream. Strict where
/// the documents are: an unknown field, a missing one, a proof where none belongs. What it finds fails the test at the end.
/// </summary>
internal sealed partial class HttpCopera : IAsyncDisposable
{
    private const string Prefix = "/public/v1/ssh";

    private readonly WebApplication _app;
    private readonly ConcurrentDictionary<CancellationTokenSource, bool> _streams = [];

    private HttpCopera()
    {
        var builder = WebApplication.CreateSlimBuilder();
        builder.Logging.ClearProviders();
        builder.Services.Configure<HostOptions>(options => options.ShutdownTimeout = TimeSpan.FromSeconds(1));
        builder.WebHost.ConfigureKestrel(options => options.Listen(IPAddress.Loopback, 0));
        _app = builder.Build();
        _app.Run(AnswerAsync);
    }

    internal FakeServer Server { get; } = new();

    internal string Origin => _app.Urls.Single();

    internal ConcurrentQueue<HttpCall> Calls { get; } = [];

    /// <summary>Where the client left the contract.</summary>
    internal ConcurrentQueue<string> Violations { get; } = [];

    /// <summary>Called when a request arrives, with its route. An exception is the answer.</summary>
    internal Func<string, ApiException?>? OnRequest { get; set; }

    /// <summary>True: the work is done, and then the connection drops without an answer.</summary>
    internal Func<string, bool>? LosesAnswer { get; set; }

    /// <summary>Events are not sent.</summary>
    internal bool IsDeaf { get; set; }

    internal int OpenStreams => _streams.Count;

    internal static async Task<HttpCopera> StartAsync()
    {
        var copera = new HttpCopera();
        await copera._app.StartAsync();
        return copera;
    }

    internal int CountOf(string route) => Calls.Count(call => call.Route == route);

    /// <summary>The connections of every event stream break.</summary>
    internal void DropStreams()
    {
        foreach (var stream in _streams.Keys)
        {
            stream.Cancel();
        }
    }

    public async ValueTask DisposeAsync()
    {
        DropStreams();
        await _app.DisposeAsync();
        Assert.True(Violations.IsEmpty, string.Join('\n', Violations));
    }

    private async Task AnswerAsync(HttpContext context)
    {
        var at = Environment.TickCount64;
        var path = context.Request.Path.Value!;
        var route = path.StartsWith(Prefix + "/", StringComparison.Ordinal) ? Route.Find(context.Request.Method, path[Prefix.Length..]) : null;
        var name = route?.Name ?? $"{context.Request.Method} {path}";
        try
        {
            if (OnRequest?.Invoke(name) is { } failure)
            {
                throw failure;
            }

            if (path.StartsWith("/oauth/", StringComparison.Ordinal))
            {
                await AnswerOAuthAsync(context, name);
            }
            else if (name == "GET /events")
            {
                Calls.Enqueue(new HttpCall(name, 200, at));
                await StreamAsync(context);
                return;
            }
            else
            {
                await AnswerRouteAsync(context, route ?? throw Violation($"{name} does not exist"));
            }
        }
        catch (ApiException exception)
        {
            await FailAsync(context, exception);
        }
        catch (ApiClientException exception) when (exception.Error == ApiClientError.NotSignedIn)
        {
            // "A 401 (any body)".
            await WriteAsync(context, 401, "Unauthorized"u8.ToArray(), "text/plain");
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            Violations.Enqueue($"{name}: {exception.GetType().Name}: {exception.Message}");
            await WriteAsync(context, 500, [], "text/plain");
        }

        Calls.Enqueue(new HttpCall(name, context.RequestAborted.IsCancellationRequested ? 0 : context.Response.StatusCode, at));
    }

    private async Task AnswerRouteAsync(HttpContext context, Route route)
    {
        var token = Authorize(context);
        var body = await ReadBodyAsync(context, route);
        var proof = context.Request.Headers["X-Key-Proof"].SingleOrDefault();
        CheckQuery(context, route.Query);
        if (proof is not null != route.IsProven)
        {
            throw Violation($"{route.Name}: X-Key-Proof is {(proof is null ? "missing" : "sent to a route that does not take it")}");
        }

        byte[] answer;
        lock (Server.Gate)
        {
            var caller = route.NeedsDevice ? Server.Authenticate(token) : default;
            answer = route.Handle(new RouteCall(Server, token, caller, route.ParametersOf(context.Request.Path.Value![Prefix.Length..]), context.Request.Query, body, proof ?? ""));
        }

        if (LosesAnswer?.Invoke(route.Name) == true)
        {
            context.Abort();
            return;
        }

        if (route.Response is null)
        {
            context.Response.StatusCode = 204;
            return;
        }

        await WriteAsync(context, route.Status, Finish(route.Response, answer, route.Name));
    }

    /// <summary>Checks an answer against its shape, so the fixture cannot agree with a mistake of the client.</summary>
    private byte[] Finish(string shape, byte[] json, string at)
    {
        var node = JsonNode.Parse(json);
        Contract.Complete(shape, node);
        foreach (var problem in Contract.Check(shape, node, $"{at} answer"))
        {
            Violations.Enqueue(problem);
        }

        Contract.AddUnknownFields(node);
        return Encoding.UTF8.GetBytes(node!.ToJsonString());
    }

    private async Task<byte[]> ReadBodyAsync(HttpContext context, Route route)
    {
        using var buffer = new MemoryStream();
        await context.Request.Body.CopyToAsync(buffer);
        var body = buffer.ToArray();
        if (route.Request is null)
        {
            return body.Length == 0 ? body : throw Violation($"{route.Name}: a body where none belongs");
        }

        if (context.Request.ContentType != "application/json")
        {
            throw Violation($"{route.Name}: Content-Type is {context.Request.ContentType}");
        }

        var problems = Contract.Check(route.Request, JsonNode.Parse(body), route.Name).ToList();
        return problems.Count == 0 ? body : throw Violation(string.Join("; ", problems));
    }

    private void CheckQuery(HttpContext context, IEnumerable<string> known)
    {
        if (context.Request.Query.Keys.Except(known).ToList() is { Count: > 0 } unknown)
        {
            throw Violation($"{context.Request.Path}: query {string.Join(", ", unknown)}");
        }
    }

    private ApiException Violation(string text)
    {
        Violations.Enqueue(text);
        return FakeServer.Fail(400, ApiErrorCode.ValidationError);
    }

    /// <summary>Copera's envelope, with the extra fields of the code.</summary>
    private async Task FailAsync(HttpContext context, ApiException exception)
    {
        var code = JsonNamingPolicy.SnakeCaseUpper.ConvertName(exception.Code.ToString());
        if (ApiDocuments.Errors.GetValueOrDefault(code) != exception.Status)
        {
            Violations.Enqueue($"the fixture answered {exception.Status} {code}");
        }

        var body = new JsonObject { ["message"] = "human-readable, not for branching", ["code"] = code };
        if (exception.Rev is { } rev)
        {
            body["rev"] = rev;
        }

        if (exception.KeyVersion is { } keyVersion)
        {
            body["keyVersion"] = keyVersion;
        }

        if (exception.VerificationId is { } verificationId)
        {
            body["verificationId"] = verificationId.ToString();
        }

        if (exception.Conflicts.Count > 0)
        {
            body["conflicts"] = new JsonArray([.. exception.Conflicts.Select(conflict => new JsonObject { ["id"] = conflict.Id, ["rev"] = conflict.Rev })]);
        }

        if (exception.TeamIds.Count > 0)
        {
            body["teamIds"] = new JsonArray([.. exception.TeamIds.Select(id => JsonValue.Create(id.ToString()))]);
        }

        if (exception.RetryAfter is { } retryAfter)
        {
            context.Response.Headers.RetryAfter = $"{(int)retryAfter.TotalSeconds}";
        }

        await WriteAsync(context, exception.Status, Encoding.UTF8.GetBytes(body.ToJsonString()));
    }

    private static async Task WriteAsync(HttpContext context, int status, byte[] body, string type = "application/json; charset=utf-8")
    {
        context.Response.StatusCode = status;
        context.Response.ContentType = type;
        await context.Response.Body.WriteAsync(body);
    }

    /// <summary>
    /// <c>GET /events</c>: the reconnection wait (3000 in production, short here), the vaults as they are, then what happens.
    /// </summary>
    private async Task StreamAsync(HttpContext context)
    {
        CheckQuery(context, []);
        var token = Authorize(context);
        ChannelReader<SyncEvent> events;
        List<SyncEvent> current;
        lock (Server.Gate)
        {
            var caller = Server.Authenticate(token);
            events = Server.Subscribe(caller, () => IsDeaf);
            current =
            [
                .. Server.GetVaults(caller).Where(vault => vault.Me.State == ApiMemberState.Active)
                    .Select(vault => new SyncEvent.VaultChanged(vault.Id, vault.ChangeSeq)),
            ];
        }

        // Not disposed: DropStreams may be cancelling it at this moment.
        var stream = CancellationTokenSource.CreateLinkedTokenSource(context.RequestAborted);
        _streams[stream] = true;
        try
        {
            context.Response.ContentType = "text/event-stream";
            await SendAsync(context, "retry: 20\n\n: ping\n\n" + string.Concat(current.Select(Format)), stream.Token);
            await foreach (var syncEvent in events.ReadAllAsync(stream.Token))
            {
                await SendAsync(context, Format(syncEvent), stream.Token);
            }
        }
        catch (OperationCanceledException)
        {
            context.Abort();
        }
        finally
        {
            _streams.TryRemove(stream, out _);
        }
    }

    private static async Task SendAsync(HttpContext context, string text, CancellationToken cancellationToken)
    {
        await context.Response.WriteAsync(text, cancellationToken);
        await context.Response.Body.FlushAsync(cancellationToken);
    }

    private string Format(SyncEvent syncEvent)
    {
        var (type, shape, data) = syncEvent switch
        {
            SyncEvent.VaultChanged change => ("vault", "VaultEvent", ApiJson.Encode(change)),
            SyncEvent.MembershipChanged change => ("membership", "MembershipEvent", ApiJson.Encode(change)),
            SyncEvent.VerificationChanged change => ("verification", "VerificationEvent", ApiJson.Encode(change)),
            SyncEvent.PairingChanged change => ("pairing", "PairingRequest", ApiJson.Encode(change.Request)),
            _ => ("", "", []),
        };
        return type.Length == 0 ? "" : $"event: {type}\ndata: {Encoding.UTF8.GetString(Finish(shape, data, $"event {type}"))}\n\n";
    }
}
