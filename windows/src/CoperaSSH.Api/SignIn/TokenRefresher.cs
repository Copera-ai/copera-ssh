namespace CoperaSSH.Api;

/// <summary>
/// The only place that reads, renews and replaces the tokens, for every request and the event stream.
/// </summary>
/// <remarks>
/// Copera rotates refresh tokens and takes a replayed one as theft: the whole sign-in dies, with no grace period. So there is
/// one refresh at a time, and the new pair is saved <b>before</b> anyone uses it. A refresh also outlives the caller that
/// started it: cancelling a request must never lose a rotated token.
/// </remarks>
internal sealed class TokenRefresher(ITokenStore store, CoperaOAuth oauth, TimeProvider time, Action signedOut)
{
    /// <summary>Refresh this long before the access token expires.</summary>
    internal static readonly TimeSpan Leeway = TimeSpan.FromSeconds(60);

    private readonly Lock _gate = new();
    private Task<AuthTokens>? _running;

    internal AuthTokens? Current
    {
        get
        {
            lock (_gate)
            {
                return store.Load();
            }
        }
    }

    internal void Replace(AuthTokens tokens)
    {
        lock (_gate)
        {
            store.Save(tokens);
        }
    }

    internal void Clear()
    {
        lock (_gate)
        {
            store.Clear();
        }
    }

    /// <summary>Tokens to send now, renewed first when they are about to expire.</summary>
    internal async Task<AuthTokens> GetValidAsync(CancellationToken cancellationToken)
    {
        var tokens = Current ?? throw new ApiClientException(ApiClientError.NotSignedIn);
        return tokens.ExpiresAt - time.GetUtcNow() > Leeway ? tokens : await RefreshAsync(tokens.AccessToken, cancellationToken);
    }

    /// <summary>
    /// Tokens newer than <paramref name="staleAccessToken"/>, renewed only when nobody did it yet. <c>NotSignedIn</c> when
    /// Copera ended the sign-in; a temporary failure keeps the tokens and comes through as it is.
    /// </summary>
    internal Task<AuthTokens> RefreshAsync(string staleAccessToken, CancellationToken cancellationToken)
    {
        lock (_gate)
        {
            if (_running is null || _running.IsCompleted)
            {
                var current = store.Load() ?? throw new ApiClientException(ApiClientError.NotSignedIn);
                if (current.AccessToken != staleAccessToken)
                {
                    return Task.FromResult(current);
                }

                _running = Task.Run(() => RunAsync(current), CancellationToken.None);
            }

            return _running.WaitAsync(cancellationToken);
        }
    }

    private async Task<AuthTokens> RunAsync(AuthTokens tried)
    {
        CoperaGrant grant;
        try
        {
            grant = await oauth.RefreshAsync(tried.RefreshToken, CancellationToken.None);
        }
        catch (SignInException exception) when (exception.Error == SignInError.GrantRevoked)
        {
            if (ReplaceIfCurrent(tried, null))
            {
                signedOut();
            }

            throw new ApiClientException(ApiClientError.NotSignedIn, innerException: exception);
        }

        return ReplaceIfCurrent(tried, grant.Tokens) ? grant.Tokens : throw new ApiClientException(ApiClientError.NotSignedIn);
    }

    /// <summary>False when the user signed out, or in again, during the refresh: that decision stands.</summary>
    private bool ReplaceIfCurrent(AuthTokens tried, AuthTokens? replacement)
    {
        lock (_gate)
        {
            if (store.Load()?.RefreshToken != tried.RefreshToken)
            {
                return false;
            }

            if (replacement is null)
            {
                store.Clear();
            }
            else
            {
                store.Save(replacement);
            }

            return true;
        }
    }
}
