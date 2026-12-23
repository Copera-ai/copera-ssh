using System.Net;
using System.Security.Cryptography;
using System.Text;
using CoperaSSH.Keys;
using Renci.SshNet;

namespace CoperaSSH.Ssh;

/// <summary>
/// One attempt to reach an authenticated connection: key, name, TCP, host key, authentication. Reports stages and log
/// lines as it goes.
/// </summary>
internal sealed class Connector(
    ConnectionRequest request, IKnownHostsStore knownHosts, Func<ConnectionInfo, BaseClient> createClient,
    Action<SessionStage> report, Action<string> log)
{
    /// <summary>For one answer of a server that is already talking to us.</summary>
    private static readonly TimeSpan ReplyTimeout = TimeSpan.FromSeconds(30);

    /// <summary>A server can send as many as it likes, before anyone signed in.</summary>
    internal const int MaxBanners = 50;

    /// <exception cref="SshFailureException">Every failure, classified.</exception>
    internal async Task<Link> ConnectAsync(CancellationToken cancellationToken)
    {
        try
        {
            using var key = await UnlockAsync(cancellationToken).ConfigureAwait(false);
            var address = await ResolveAsync(cancellationToken).ConfigureAwait(false);
            report(new SessionStage.Connecting(address));
            log($"Connecting to {request.Host} ({address}) port {request.Port}");
            var known = await knownHosts.FindAsync(request.Host, request.Port, cancellationToken).ConfigureAwait(false);
            var (link, unknown) = await AttemptAsync(known, key, cancellationToken).ConfigureAwait(false);
            if (link is not null)
            {
                return link;
            }

            var accepted = new KnownHostEntry(
                request.Host, request.Port, HostKeys.WireType(unknown), Convert.ToBase64String(unknown));
            var decision = await AskAsync(accepted, known.Count > 0, cancellationToken).ConfigureAwait(false);

            // The key the user saw is the only one the second connection accepts.
            (link, _) = await AttemptAsync([accepted], key, cancellationToken, pinned: true).ConfigureAwait(false);
            if (decision == HostKeyDecision.TrustAndSave)
            {
                await SaveAsync(accepted).ConfigureAwait(false);
            }

            return link!;
        }
        catch (Exception exception) when (exception is not SshFailureException)
        {
            throw cancellationToken.IsCancellationRequested
                ? new SshFailureException(new SshFailure.Cancelled(), exception)
                : new SshFailureException(Failures.Classify(exception, request, []), exception);
        }
    }

    /// <summary>
    /// Connects and authenticates. SSH.NET checks the host key on its receive thread with the connect timeout running, so
    /// a person cannot be asked there: an unknown key ends this connection and is returned instead of a link.
    /// </summary>
    private async Task<(Link? Link, byte[] UnknownKey)> AttemptAsync(
        IReadOnlyList<KnownHostEntry> known, IPrivateKeySource? key, CancellationToken cancellationToken, bool pinned = false)
    {
        var authentication = new Authentication(request, cancellationToken)
        {
            Started = method =>
            {
                report(new SessionStage.Authenticating(method));
                log($"Authenticating as {request.Username} with {method}");
            },
        };
        var info = new ConnectionInfo(request.Host, request.Port, request.Username, authentication.CreateMethods(key))
        {
            Timeout = request.ConnectTimeout,
        };
        var banners = 0;
        info.AuthenticationBanner += (_, banner) =>
        {
            if (++banners <= MaxBanners)
            {
                log($"Server message: {LogText.Clean(banner.BannerMessage)}");
            }
            else if (banners == MaxBanners + 1)
            {
                log("The server sends more messages. They are not shown.");
            }
        };
        Algorithms.Apply(info, request.LegacyAlgorithms, known.Select(entry => entry.KeyType));

        var client = createClient(info);
        client.ErrorOccurred += (_, _) => authentication.End();
        byte[] unknown = [];
        SshFailure? refusal = null;
        client.HostKeyReceived += (_, received) =>
        {
            var type = HostKeys.DisplayType(HostKeys.WireType(received.HostKey));
            var fingerprint = SshFingerprint.Sha256(received.HostKey);
            log($"Server host key: {type} {fingerprint}");
            report(new SessionStage.HostKey(type, fingerprint));
            var verdict = HostKeys.Check(known, received.HostKey);
            received.CanTrust = verdict is HostKeyVerdict.Trusted;
            info.Timeout = ReplyTimeout;
            if (verdict is HostKeyVerdict.Changed { Stored: var stored })
            {
                refusal = new SshFailure.HostKeyChanged(new HostKeyChange(
                    HostKeys.DisplayName(request.Host, request.Port), type, stored.Fingerprint, fingerprint, pinned ? null : stored));
            }
            else if (verdict is HostKeyVerdict.Unknown)
            {
                unknown = received.HostKey;
                refusal = pinned ? new SshFailure.HostKeyRejected() : null;
            }
        };

        // Not every wait inside SSH.NET sees the token. Closing the session ends the others.
        await using var registration = cancellationToken.Register(() => Task.Run(() => authentication.Session?.Dispose()));
        var connecting = Task.Run(() => client.ConnectAsync(cancellationToken), CancellationToken.None);
        try
        {
            await connecting.WaitAsync(cancellationToken).ConfigureAwait(false);
            log($"Connected: {info.ServerVersion}, {info.CurrentKeyExchangeAlgorithm}, {info.CurrentServerEncryption}");
            return (new Link(client, SshNetInternals.SessionOf(client), request.Keepalive), []);
        }
        catch (Exception exception)
        {
            _ = connecting.ContinueWith(_ => client.Dispose(), TaskScheduler.Default);
            if (cancellationToken.IsCancellationRequested)
            {
                throw new SshFailureException(new SshFailure.Cancelled(), exception);
            }

            if (refusal is not null)
            {
                throw new SshFailureException(refusal, exception);
            }

            if (unknown.Length > 0)
            {
                return (null, unknown);
            }

            throw new SshFailureException(Failures.Classify(exception, request, authentication.ServerMethods), exception);
        }
        finally
        {
            authentication.End();
        }
    }

    private async Task<string> ResolveAsync(CancellationToken cancellationToken)
    {
        report(new SessionStage.Resolving());
        var addresses = await Dns.GetHostAddressesAsync(request.Host, cancellationToken)
            .WaitAsync(request.ConnectTimeout, cancellationToken).ConfigureAwait(false);
        return addresses.Length > 0 ? addresses[0].ToString() : throw new SshFailureException(new SshFailure.Dns(request.Host));
    }

    private async Task<HostKeyDecision> AskAsync(KnownHostEntry entry, bool otherTypesKnown, CancellationToken cancellationToken)
    {
        var question = new UnknownHostKey(entry.DisplayName, entry.DisplayKeyType, entry.Fingerprint, otherTypesKnown);
        var decision = await request.Prompts.ConfirmHostKeyAsync(question, cancellationToken).ConfigureAwait(false);
        log(decision switch
        {
            HostKeyDecision.TrustAndSave => "Host key accepted; it is saved after authentication",
            HostKeyDecision.TrustOnce => "Host key accepted for this connection",
            _ => "Host key not accepted",
        });
        return decision is HostKeyDecision.TrustAndSave or HostKeyDecision.TrustOnce
            ? decision
            : throw new SshFailureException(new SshFailure.HostKeyRejected());
    }

    /// <summary>The connection works by now: a store that cannot save must not end it. The next connection asks again.</summary>
    private async Task SaveAsync(KnownHostEntry entry)
    {
        try
        {
            await knownHosts.SaveAsync(entry, CancellationToken.None).ConfigureAwait(false);
        }
#pragma warning disable CA1031 // The store is the app's code and may fail in any way.
        catch (Exception exception)
#pragma warning restore CA1031
        {
            log($"The host key could not be saved: {exception.Message}");
        }
    }

    /// <summary>The stored passphrase first, then up to three questions, all before any network use.</summary>
    private async Task<Algorithms.UserKey?> UnlockAsync(CancellationToken cancellationToken)
    {
        if (request.Identity is not { } identity)
        {
            return null;
        }

        var passphrase = identity.StoredPassphrase;
        var questions = 0;
        while (true)
        {
            if (identity.IsEncrypted && passphrase is null)
            {
                passphrase = await request.Prompts
                    .RespondAsync(new AuthPrompt.Passphrase(identity.Label) { IsRetry = questions > 0 }, cancellationToken)
                    .ConfigureAwait(false) ?? throw new SshFailureException(new SshFailure.Cancelled());
                questions++;
            }

            try
            {
                using var opened = await identity.DecryptAsync(passphrase, cancellationToken).ConfigureAwait(false);
                return Load(opened);
            }
            catch (SshKeyException exception) when (exception.Error is SshKeyError.WrongPassphrase or SshKeyError.PassphraseRequired
                && identity.IsEncrypted && questions < Authentication.MaxAttempts)
            {
                log($"Wrong passphrase for the key {identity.Label}");
                passphrase = null;
            }
            catch (SshKeyException exception)
            {
                throw new SshFailureException(new SshFailure.Setup($"The key {identity.Label} could not be used. {exception.Message}"), exception);
            }
        }
    }

    private Algorithms.UserKey Load(SshPrivateKey key)
    {
        var text = Encoding.UTF8.GetBytes(key.ToOpenSshText());
        try
        {
            using var stream = new MemoryStream(text);
            return new Algorithms.UserKey(new PrivateKeyFile(stream), request.LegacyAlgorithms);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(text);
        }
    }
}
