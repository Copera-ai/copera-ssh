using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO.Pipelines;
using System.Net;
using System.Text;
using CoperaSSH.Crypto;
using static CoperaSSH.Api.Tests.FakeCopera;

namespace CoperaSSH.Api.Tests;

public class EventTests
{
    private const string Id = "aaaaaaaaaaaaaaaaaaaaaaaa";

    private const string VaultEvent = $$"""
        event: vault
        data: {"vaultId":"{{Id}}","changeSeq":12}


        """;

    private static readonly ObjectId Vault = ObjectId.Parse(Id);

    private static readonly SyncEvent Connected = new SyncEvent.Connected();

    private static readonly SyncEvent Disconnected = new SyncEvent.Disconnected();

    private static readonly SyncEvent Changed = new SyncEvent.VaultChanged(Vault, 12);

    [Fact]
    public async Task Known_events_come_through_and_the_stream_reconnects()
    {
        const string Stream = $$"""
            retry: 1

            {{VaultEvent}}: ping

            event: membership
            data: {"vaultId":"{{Id}}","reason":"member-added","userId":"{{Id}}"}

            event: membership
            data: {"vaultId":"{{Id}}","reason":"something-new","userId":null}

            event: mystery
            data: {}

            event: vault
            data: not json

            event: verification
            data: {"id":"{{Id}}","vaultId":"{{Id}}","status":"revealed","round":3}

            event: pairing
            data: {"id":"{{Id}}","deviceId":"{{Id}}","deviceName":"PC","devicePublicKey":"P","commitment":"C","nonce":null,"status":"pending","expiresAt":"t"}


            """;
        using var server = new FakeCopera(_ => Events(Stream));
        using var client = server.Client(new InMemoryTokenStore(Tokens()));
        Assert.Equal(
            [
                Connected,
                Changed,
                new SyncEvent.MembershipChanged(Vault, ApiMembershipReason.MemberAdded, Vault),
                new SyncEvent.MembershipChanged(Vault, ApiMembershipReason.Unknown),
                new SyncEvent.VerificationChanged(Vault, Vault, ApiVerificationStatus.Revealed, 3),
                new SyncEvent.PairingChanged(new ApiPairingRequest(Vault, Vault, "PC", "P", "C", ApiPairingStatus.Pending, "t")),
                Disconnected,
                Connected,
            ],
            await Take(client, 8));
        Assert.All(server.Requests, request => Assert.Equal(("/events", "text/event-stream", "a1"), (request.Path, request.Accept, request.Bearer)));
    }

    [Fact]
    public async Task A_silent_stream_is_dropped_and_opened_again()
    {
        using var server = new FakeCopera(_ => Events(VaultEvent, keepOpen: true));
        using var client = server.Client(new InMemoryTokenStore(Tokens()), timing: Fast with { IdleTimeout = TimeSpan.FromMilliseconds(100) });
        Assert.Equal([Connected, Changed, Disconnected, Connected], await Take(client, 4));
    }

    [Fact]
    public async Task Pings_keep_a_quiet_stream_open()
    {
        var pipe = new Pipe();
        using var server = new FakeCopera(_ => Events(pipe.Reader.AsStream()));
        using var client = server.Client(new InMemoryTokenStore(Tokens()), timing: Fast with { IdleTimeout = TimeSpan.FromMilliseconds(400) });
        var events = Take(client, 2);
        for (var ping = 0; ping < 10; ping++)
        {
            await pipe.Writer.WriteAsync(": ping\n\n"u8.ToArray());
            await Task.Delay(60);
        }

        await pipe.Writer.WriteAsync(Encoding.UTF8.GetBytes(VaultEvent));
        Assert.Equal([Connected, Changed], await events);
    }

    [Fact]
    public async Task A_401_renews_the_token_and_connects_again()
    {
        using var server = new FakeCopera(request => request switch
        {
            { Path: "/oauth/token" } => NewTokens(),
            { Bearer: "a2" } => Events(VaultEvent, keepOpen: true),
            _ => Error(401, "UNAUTHORIZED"),
        });
        using var client = server.Client(new InMemoryTokenStore(Tokens()));
        Assert.Equal([Connected, Changed], await Take(client, 2));
        Assert.Single(server.To("/oauth/token"));
    }

    [Fact]
    public async Task The_stream_ends_when_the_sign_in_is_over_or_there_is_none()
    {
        using var server = new FakeCopera(request =>
            request.Path == "/oauth/token" ? Error(400, "INVALID_GRANT") : Error(401, "UNAUTHORIZED"));
        using var client = server.Client(new InMemoryTokenStore(Tokens()));
        Assert.Empty(await Take(client, 100));
        Assert.False(client.IsSignedIn);
        Assert.Empty(await Take(client, 100));
        using var unconfigured = new ApiClient(new ApiConfiguration(null), new InMemoryTokenStore(Tokens()));
        Assert.Empty(await Take(unconfigured, 100));
    }

    [Fact]
    public async Task Failures_and_short_streams_back_off()
    {
        ConcurrentQueue<long> times = [];
        using var server = new FakeCopera(_ =>
        {
            times.Enqueue(Stopwatch.GetTimestamp());
            return times.Count < 3 ? throw new HttpRequestException("offline") : Events("");
        });
        using var client = server.Client(new InMemoryTokenStore(Tokens()));
        await Take(client, 6);
        // 10, 20, 40, 40 ms: without a backoff every gap would stay near 10 ms.
        var stamps = times.ToArray();
        Assert.True(Stopwatch.GetElapsedTime(stamps[0], stamps[4]) >= TimeSpan.FromMilliseconds(105));
    }

    [Fact]
    public async Task Retry_after_is_obeyed()
    {
        ConcurrentQueue<long> times = [];
        using var server = new FakeCopera(_ =>
        {
            times.Enqueue(Stopwatch.GetTimestamp());
            if (times.Count > 1)
            {
                return Events(VaultEvent, keepOpen: true);
            }

            var busy = Error(429, "RATE_LIMITED");
            busy.Headers.Add("Retry-After", "1");
            return busy;
        });
        using var client = server.Client(new InMemoryTokenStore(Tokens()));
        Assert.Equal([Connected, Changed], await Take(client, 2));
        var stamps = times.ToArray();
        Assert.True(Stopwatch.GetElapsedTime(stamps[0], stamps[1]) >= TimeSpan.FromMilliseconds(950));
    }

    [Fact]
    public async Task Tokens_that_cannot_be_read_for_now_only_delay_the_stream()
    {
        using var server = new FakeCopera(_ => Events(VaultEvent, keepOpen: true));
        var store = new RecordingTokenStore(Tokens()) { FailLoads = true };
        using var client = server.Client(store);
        var events = Take(client, 2);
        await Task.Delay(50);
        Assert.False(events.IsCompleted);
        store.FailLoads = false;
        Assert.Equal([Connected, Changed], await events);
    }

    private static HttpResponseMessage Events(string text, bool keepOpen = false)
    {
        if (!keepOpen)
        {
            return Events(new MemoryStream(Encoding.UTF8.GetBytes(text)));
        }

        var pipe = new Pipe();
        pipe.Writer.WriteAsync(Encoding.UTF8.GetBytes(text)).AsTask().Wait();
        return Events(pipe.Reader.AsStream());
    }

    private static HttpResponseMessage Events(Stream stream) => new(HttpStatusCode.OK) { Content = new StreamContent(stream) };

    /// <summary>The first events, or all of them when the stream ends before.</summary>
    private static async Task<List<SyncEvent>> Take(ApiClient client, int count)
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        return await client.GetEventsAsync(deadline.Token).Take(count).ToListAsync(deadline.Token);
    }
}
