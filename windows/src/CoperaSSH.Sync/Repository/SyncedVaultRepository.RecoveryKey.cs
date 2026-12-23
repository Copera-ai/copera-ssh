using System.Diagnostics;
using CoperaSSH.Api;
using CoperaSSH.Crypto;
using Microsoft.Data.Sqlite;

namespace CoperaSSH.Sync;

// A new recovery key (docs/E2E.md §5.4). Here because a change whose answer was lost is settled by a later sync.
public sealed partial class SyncedVaultRepository
{
    private const int MaxRecoveryAttempts = 3;

    /// <summary>What to tell the user about their recovery key, also after a restart.</summary>
    public RecoveryKeyNotice RecoveryKeyNotice
    {
        get
        {
            lock (_state)
            {
                return _stopped ? RecoveryKeyNotice.None : _cache.GetRecoveryChange()?.Notice ?? RecoveryKeyNotice.None;
            }
        }
    }

    /// <summary>The user read how the change ended. One that is not settled yet stays.</summary>
    public Task AcknowledgeRecoveryKeyNoticeAsync() => Run(() =>
    {
        if (!_stopped && _cache.GetRecoveryChange() is { Notice: not RecoveryKeyNotice.Unconfirmed })
        {
            _cache.DeleteRecoveryChange();
        }

        return true;
    });

    /// <summary>
    /// Uploads a new recovery key and makes sure which one works. When that cannot be known now, the new key is returned all
    /// the same, not confirmed: the previous one may be dead already.
    /// </summary>
    /// <exception cref="SyncException"><see cref="SyncError.RecoveryKeyChangedElsewhere"/>.</exception>
    internal Task<RecoveryKeyChange> RotateRecoveryKeyAsync() => ExclusiveAsync(async cancellationToken =>
    {
        // From the server: another device may have changed it since this one unlocked.
        var previous = await GetRecoveryWrapAsync(cancellationToken) ?? throw new SyncException(SyncError.InvalidState, "no keys");
        var (recoveryKey, wrap) = RecoveryPath.Rotate(_context.AccountKey, _context.UserId);
        using (recoveryKey)
        {
            var change = new RecoveryChange(Base64Url.Encode(wrap), previous, RecoveryKeyNotice.Unconfirmed);
            var before = _cache.GetRecoveryChange();
            _cache.SaveRecoveryChange(change); // Before the upload, so a restart in the middle is settled too.
            for (var attempt = 0; attempt < MaxRecoveryAttempts; attempt++)
            {
                try
                {
                    await _api.PutRecoveryWrapAsync(change.Sent, _context.Proof, cancellationToken);
                    ConfirmRecoveryKey(change);
                    return new RecoveryKeyChange(recoveryKey.Encoded, IsConfirmed: true);
                }
                catch (Exception exception) when (LostAnswer.IsSettled(exception) && attempt == 0)
                {
                    RestoreRecoveryChange(before); // Nothing changed: the key the user has goes on working.
                    throw;
                }
                catch (Exception exception) when (IsConnectionFailure(exception))
                {
                    // It may have arrived.
                }

                string? current;
                try
                {
                    current = await GetRecoveryWrapAsync(cancellationToken);
                }
                catch (Exception exception) when (IsConnectionFailure(exception))
                {
                    break;
                }

                if (current == change.Sent)
                {
                    ConfirmRecoveryKey(change);
                    return new RecoveryKeyChange(recoveryKey.Encoded, IsConfirmed: true);
                }

                if (current != change.Previous)
                {
                    _cache.DeleteRecoveryChange();
                    throw new SyncException(SyncError.RecoveryKeyChangedElsewhere);
                }
            }

            RequestSync(refresh: true);
            return new RecoveryKeyChange(recoveryKey.Encoded, IsConfirmed: false);
        }
    });

    /// <summary>In a round. A failure leaves it for the next one, and does not stop the vaults.</summary>
    private async Task SettleRecoveryKeyAsync(CancellationToken cancellationToken)
    {
        if (_cache.GetRecoveryChange() is not { Notice: RecoveryKeyNotice.Unconfirmed } change)
        {
            return;
        }

        try
        {
            var current = await GetRecoveryWrapAsync(cancellationToken);
            if (current == change.Previous)
            {
                try
                {
                    await _api.PutRecoveryWrapAsync(change.Sent, _context.Proof, cancellationToken);
                    current = change.Sent;
                }
                catch (ApiException exception) when (exception is { Status: < 500, RetryAfter: null })
                {
                    Settle(RecoveryKeyNotice.PreviousKeyWorks); // The server refuses the new one.
                    return;
                }
            }

            if (current == change.Sent)
            {
                ConfirmRecoveryKey(change);
            }

            Settle(current == change.Sent ? RecoveryKeyNotice.NewKeyWorks : RecoveryKeyNotice.ChangedElsewhere);
        }
        catch (ApiException)
        {
            // Not now.
        }

        void Settle(RecoveryKeyNotice notice)
        {
            _cache.SaveRecoveryChange(change with { Notice = notice });
            Raise(new SyncNotification.RecoveryKey(notice));
        }
    }

    private async Task<string?> GetRecoveryWrapAsync(CancellationToken cancellationToken) =>
        (await _api.GetKeyBundleAsync(cancellationToken))?.RecoveryWrap;

    private void ConfirmRecoveryKey(RecoveryChange change)
    {
        try
        {
            _cache.InTransaction(() =>
            {
                _cache.DeleteRecoveryChange();
                if (_cache.GetAccount() is { } account)
                {
                    _cache.SaveAccount(account with { Bundle = account.Bundle with { RecoveryWrap = change.Sent } });
                }
            });
        }
        catch (SqliteException exception)
        {
            // The key works, and the user has to see it. The next sync finds the change unsettled and settles it.
            Trace.TraceError($"The new recovery wrap was not cached: {exception.SqliteErrorCode}");
        }
    }

    private void RestoreRecoveryChange(RecoveryChange? change)
    {
        if (change is null)
        {
            _cache.DeleteRecoveryChange();
        }
        else
        {
            _cache.SaveRecoveryChange(change);
        }
    }

    private static bool IsConnectionFailure(Exception exception) =>
        exception is ApiException or ApiClientException or SignInException or OperationCanceledException;
}
