using System.Net;
using System.Net.ServerSentEvents;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Threading.Channels;

namespace CoperaSSH.Api;

/// <summary>The timings of the event stream; tests use short ones.</summary>
internal sealed record EventTiming
{
    /// <summary>The first wait before connecting again. It doubles every time, up to <see cref="MaxBackoff"/>.</summary>
    internal TimeSpan InitialBackoff { get; init; } = TimeSpan.FromSeconds(1);

    internal TimeSpan MaxBackoff { get; init; } = TimeSpan.FromSeconds(30);

    /// <summary>Every wait changes by up to this fraction, so apps do not come back all at once.</summary>
    internal double Jitter { get; init; } = 0.2;

    /// <summary>Silence for this long means a dead connection: the server pings every 15 s.</summary>
    internal TimeSpan IdleTimeout { get; init; } = TimeSpan.FromSeconds(60);

    /// <summary>
    /// Only a stream that lasted this long resets the backoff. One the server closes at once (too many open streams) keeps
    /// backing off.
    /// </summary>
    internal TimeSpan StableConnection { get; init; } = TimeSpan.FromSeconds(30);
}

public sealed partial class ApiClient
{
    /// <summary>The longest <c>Retry-After</c> the event stream obeys.</summary>
    private static readonly TimeSpan MaxRetryAfter = TimeSpan.FromMinutes(5);

    public async IAsyncEnumerable<SyncEvent> GetEventsAsync([EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        var channel = Channel.CreateUnbounded<SyncEvent>();
        var pump = PumpEventsAsync(channel.Writer, stop.Token);
        try
        {
            await foreach (var syncEvent in channel.Reader.ReadAllAsync(cancellationToken))
            {
                yield return syncEvent;
            }
        }
        finally
        {
            await stop.CancelAsync();
            await pump;
        }
    }

    internal static SyncEvent? ParseEvent(string type, ReadOnlySpan<byte> data) => type switch
    {
        "vault" => ApiJson.TryDecode<SyncEvent.VaultChanged>(data),
        "membership" => ApiJson.TryDecode<SyncEvent.MembershipChanged>(data),
        "verification" => ApiJson.TryDecode<SyncEvent.VerificationChanged>(data),
        "pairing" => ApiJson.TryDecode<ApiPairingRequest>(data) is { } request ? new SyncEvent.PairingChanged(request) : null,
        _ => null,
    };

    private async Task PumpEventsAsync(ChannelWriter<SyncEvent> events, CancellationToken cancellationToken)
    {
        try
        {
            await ConnectForeverAsync(events, cancellationToken);
            events.Complete();
        }
        catch (OperationCanceledException)
        {
            events.Complete();
        }
        catch (Exception exception)
        {
            events.Complete(exception);
        }
    }

    private async Task ConnectForeverAsync(ChannelWriter<SyncEvent> events, CancellationToken cancellationToken)
    {
        var backoff = _timing.InitialBackoff;
        var serverRetry = TimeSpan.Zero;
        var refreshed = false;
        while (_configuration.Origin is not null)
        {
            var wait = serverRetry;
            try
            {
                var tokens = await _tokens.GetValidAsync(cancellationToken);
                using var request = NewRequest(HttpMethod.Get, _configuration.ApiUrl("events"), tokens, "text/event-stream");
                using var idle = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
                idle.CancelAfter(_timing.IdleTimeout);
                using var response = await _http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, idle.Token);
                if (response.StatusCode == HttpStatusCode.Unauthorized)
                {
                    await _tokens.RefreshAsync(tokens.AccessToken, cancellationToken);
                    if (!refreshed)
                    {
                        refreshed = true;
                        continue; // at once, the first time only
                    }
                }
                else if (response.StatusCode == HttpStatusCode.OK)
                {
                    refreshed = false;
                    var opened = _time.GetTimestamp();
                    await events.WriteAsync(new SyncEvent.Connected(), cancellationToken);
                    wait = serverRetry = await ReadEventsAsync(response, events, idle, cancellationToken) ?? serverRetry;
                    await events.WriteAsync(new SyncEvent.Disconnected(), cancellationToken);
                    if (_time.GetElapsedTime(opened) >= _timing.StableConnection)
                    {
                        backoff = _timing.InitialBackoff;
                    }
                }
                else if (ApiException.ParseRetryAfter(response.Headers, _time.GetUtcNow()) is { } retryAfter)
                {
                    wait = retryAfter < MaxRetryAfter ? retryAfter : MaxRetryAfter;
                }
            }
            catch (ApiClientException exception) when (exception.Error == ApiClientError.NotSignedIn)
            {
                return;
            }
            catch (Exception) when (!cancellationToken.IsCancellationRequested)
            {
                // Offline, or the token could not be read or renewed for now: back off and try again. Whatever it was, nobody
                // else opens the stream again.
            }

            await Task.Delay(Jittered(wait > backoff ? wait : backoff), cancellationToken);
            backoff = backoff * 2 < _timing.MaxBackoff ? backoff * 2 : _timing.MaxBackoff;
        }
    }

    /// <summary>Reads until the stream drops or goes silent. Returns the reconnection wait the server asked for.</summary>
    private async Task<TimeSpan?> ReadEventsAsync(
        HttpResponseMessage response, ChannelWriter<SyncEvent> events, CancellationTokenSource idle, CancellationToken cancellationToken)
    {
        TimeSpan? retry = null;
        try
        {
            await using var body = await response.Content.ReadAsStreamAsync(idle.Token);
            await using var stream = new IdleTimeoutStream(body, idle, _timing.IdleTimeout);
            var parser = SseParser.Create(stream, ParseEvent);
            try
            {
                await foreach (var item in parser.EnumerateAsync(cancellationToken))
                {
                    if (item.Data is { } syncEvent)
                    {
                        await events.WriteAsync(syncEvent, cancellationToken);
                    }
                }
            }
            finally
            {
                retry = parser.ReconnectionInterval is { } interval && interval > TimeSpan.Zero ? interval : null;
            }
        }
        catch (Exception exception) when (!cancellationToken.IsCancellationRequested
            && exception is HttpRequestException or IOException or OperationCanceledException)
        {
            // Dropped or silent.
        }

        return retry;
    }

    private TimeSpan Jittered(TimeSpan delay) => delay * (1 + (_timing.Jitter * ((Random.Shared.NextDouble() * 2) - 1)));

    /// <summary>Every read, pings included, moves the idle deadline.</summary>
    private sealed class IdleTimeoutStream(Stream inner, CancellationTokenSource idle, TimeSpan timeout) : Stream
    {
        public override bool CanRead => true;

        public override bool CanSeek => false;

        public override bool CanWrite => false;

        public override long Length => throw new NotSupportedException();

        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }

        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            idle.CancelAfter(timeout);
            return await inner.ReadAsync(buffer, idle.Token);
        }

        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) =>
            ReadAsync(buffer.AsMemory(offset, count), cancellationToken).AsTask();

        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();

        public override void SetLength(long value) => throw new NotSupportedException();

        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        public override void Flush() => throw new NotSupportedException();
    }
}
