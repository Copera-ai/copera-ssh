using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

/// <summary>
/// "Sign in to sync": moves the vaults of this PC into the account that signed in. The personal one goes into the account's
/// personal vault, every other one into a new shared vault of the same name. It only reads the vaults of this PC: the caller
/// deletes them after <see cref="MoveOutcome.Finished"/>, and until then asks <see cref="AdvanceAsync"/> again after each sync
/// and at every launch. What the account has is never replaced, unless it is what this move wrote. UI thread only, one call at
/// a time.
/// </summary>
internal sealed class LocalVaultMove(ILocalVaults local, IMoveDestination account, ObjectId member, MoveJournal journal)
{
    /// <summary>What was copied in this run of the app: when it is missing afterwards, someone discarded it.</summary>
    private readonly Dictionary<ItemId, string> _copiedNow = [];
    private readonly HashSet<(ObjectId Source, string Tag)> _tagsNow = [];

    /// <summary>Why something could not be saved or made. Tried again when the person asks, or at the next launch.</summary>
    private readonly Dictionary<ItemId, string> _failures = [];
    private readonly Dictionary<ObjectId, string> _vaultFailures = [];

    /// <summary>Vaults this run made: only this PC wrote to them.</summary>
    private readonly HashSet<ObjectId> _made = [];

    /// <summary>Vaults of this PC whose target may be written to in this pass.</summary>
    private readonly HashSet<ObjectId> _cleared = [];

    /// <summary>The same, because a person said so.</summary>
    private readonly HashSet<ObjectId> _confirmed = [];

    /// <summary>Vaults of this PC whose target is not only this member's any more.</summary>
    private readonly HashSet<ObjectId> _changed = [];

    /// <summary>What the account shows under the id of an item, and what that means for it.</summary>
    private enum Place
    {
        /// <summary>Nothing, or exactly what this move put there before.</summary>
        Free,
        IsThere,

        /// <summary>Something else: the item goes next to it, under a new id.</summary>
        Taken,

        /// <summary>What the account has there counts, and nothing is added.</summary>
        StaysAsItIs,

        /// <summary>Only once the vault was pulled.</summary>
        Unknown,
    }

    /// <summary>Copies what is not in the account yet, and looks at what arrived.</summary>
    internal Task<MoveOutcome> AdvanceAsync() => RunAsync(isRetry: false);

    /// <summary>"Try again": also sends what was refused, and copies what was discarded.</summary>
    internal Task<MoveOutcome> RetryAsync()
    {
        _copiedNow.Clear();
        _tagsNow.Clear();
        _failures.Clear();
        _vaultFailures.Clear();
        return RunAsync(isRetry: true);
    }

    /// <summary>"Use a new vault": the rest, and what is there already, goes into one made now.</summary>
    internal Task<MoveOutcome> UseNewVaultsAsync()
    {
        foreach (var source in _changed)
        {
            journal.Set(source, null);
        }

        return RetryAsync();
    }

    /// <summary>"Continue there": into the vault as it is shared now.</summary>
    internal Task<MoveOutcome> ContinueThereAsync()
    {
        _confirmed.UnionWith(_changed);
        return RetryAsync();
    }

    /// <summary>"Move them here": into this account, whichever one began.</summary>
    internal Task<MoveOutcome> MoveHereAsync()
    {
        journal.MoveHere(member);
        return RetryAsync();
    }

    private async Task<MoveOutcome> RunAsync(bool isRetry)
    {
        if (!journal.Begin(member))
        {
            return !await LocalItems.HasAnyAsync(local)
                ? new MoveOutcome.Nothing()
                : new MoveOutcome.Stopped(new MoveProblem(
                    [], Question: journal.Account is null ? MoveQuestion.OfUnknownAccount : MoveQuestion.OfAnotherAccount));
        }

        if (await account.GetPersonalAsync() is not { } personal)
        {
            return new MoveOutcome.Waiting();
        }

        _cleared.Clear();
        var total = new Left();
        List<string> changedNames = [];
        var (items, vaults) = (0, 0);
        foreach (var source in await local.GetVaultsAsync())
        {
            var wasChanged = _changed.Remove(source.Id);
            var content = await ReadAsync(source);
            items += content.Versions.Count;
            vaults += source.Kind == VaultKind.Personal ? 0 : 1;
            if (IsDone(content))
            {
                continue;
            }

            if (await FindTargetAsync(source, personal.Id) is not { } target)
            {
                if (_vaultFailures.TryGetValue(source.Id, out var reason))
                {
                    total.Add(source.Name, reason);
                }
                else
                {
                    total.IsWaiting = true;
                }

                continue;
            }

            if (source.Kind == VaultKind.Personal)
            {
                _cleared.Add(source.Id);
            }

            var left = new Left();
            if (!wasChanged || await ClearAsync(target, source.Id, left)) // The question stays until it is answered, or settled.
            {
                await MoveAsync(content, target, left, isRetry);
            }

            if (left.Hold is { } hold)
            {
                left = new Left();
                if (hold.Failure is null)
                {
                    _changed.Add(source.Id);
                    changedNames.Add(source.Name);
                }
                else if (account.IsUpToDate(personal.Id))
                {
                    left.Add(source.Name, hold.Failure);
                }
                else
                {
                    left.IsWaiting = true;
                }
            }
            else if (left is { Names.Count: 0, IsWaiting: false })
            {
                journal.Update(source.Id, entry => entry.IsComplete = true);
            }

            total.Add(left);
        }

        return changedNames.Count > 0 ? new MoveOutcome.Stopped(new MoveProblem([.. changedNames], Question: MoveQuestion.VaultChanged))
            : total.Names.Count > 0 ? new MoveOutcome.Stopped(new MoveProblem([.. total.Names], total.Reason))
            : total.IsWaiting ? new MoveOutcome.Waiting()
            : new MoveOutcome.Finished(items, vaults, journal.Copies);
    }

    private async Task<Content> ReadAsync(Vault vault)
    {
        var snapshot = await local.GetSnapshotAsync(vault.Id);
        var moved = LocalItems.For(snapshot, vault.Id).Select(item => item.Id).ToHashSet();
        var versions = await local.GetItemVersionsAsync(vault.Id);
        return new Content(vault, snapshot, versions.Where(version => moved.Contains(version.Key)).ToDictionary());
    }

    /// <summary>
    /// Everything arrived before, and nothing was edited on this PC since. That the vault or an item was deleted in the account
    /// after that changes nothing.
    /// </summary>
    private bool IsDone(Content content) =>
        journal.Find(content.Vault.Id) is { IsComplete: true } entry && entry.Tags.IsSupersetOf(content.Snapshot.Tags)
        && content.Versions.All(version => entry.HasArrived(version.Key, version.Value));

    /// <summary>
    /// <c>null</c>: not known yet, or it could not be made (<see cref="_vaultFailures"/>). Another target than before starts
    /// empty.
    /// </summary>
    private async Task<ObjectId?> FindTargetAsync(Vault source, ObjectId personal)
    {
        var entry = journal.Find(source.Id);
        if (source.Kind == VaultKind.Personal)
        {
            if (entry?.Target != personal)
            {
                journal.Set(source.Id, new MoveJournal.Entry { Target = personal });
            }

            return personal;
        }

        var known = await account.GetVaultsAsync();
        if (entry?.Target is { } target && known.Any(vault => vault.Id == target))
        {
            return target;
        }

        // Only the server can tell that it is not there.
        if (!account.IsUpToDate(personal) || _vaultFailures.ContainsKey(source.Id))
        {
            return null;
        }

        if (entry is { Target: null, KnownBefore: { } before }
            && await FindMadeAsync(source, known.Where(vault => !before.Contains(vault.Id))) is { } made)
        {
            journal.Set(source.Id, new MoveJournal.Entry { Target = made });
            return made;
        }

        journal.Set(source.Id, new MoveJournal.Entry { KnownBefore = [.. known.Select(vault => vault.Id)] });
        try
        {
            var id = (await account.CreateSharedVaultAsync(source.Name)).Id;
            _made.Add(id);
            journal.Set(source.Id, new MoveJournal.Entry { Target = id });
            return id;
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            _vaultFailures[source.Id] = AccountText.Describe(exception);
            return null;
        }
    }

    /// <summary>
    /// The vault of a creation whose answer never came. A name proves nothing, anybody can share a vault of that name: it has
    /// to be this member's, shared with nobody and never written to. In doubt <c>null</c>: one more empty vault does no harm.
    /// </summary>
    private async Task<ObjectId?> FindMadeAsync(Vault source, IEnumerable<Vault> fresh)
    {
        List<ObjectId> own = [];
        foreach (var vault in fresh.Where(vault => vault.Kind != VaultKind.Personal && vault.Name == source.Name))
        {
            try
            {
                if (await account.GetStandingAsync(vault.Id) is { IsOwner: true, IsShared: false, IsUntouched: true })
                {
                    own.Add(vault.Id);
                }
            }
            catch (Exception exception) when (exception is not OutOfMemoryException)
            {
                return null;
            }
        }

        return own.Count == 1 ? own[0] : null;
    }

    /// <summary>
    /// Before the first write of a pass: the target is still this member's, and nobody else sees it. False when it may not be
    /// written to; <see cref="Left.Hold"/> says why.
    /// </summary>
    private async Task<bool> ClearAsync(ObjectId target, ObjectId source, Left left)
    {
        if (_cleared.Contains(source) || _confirmed.Contains(source))
        {
            return true;
        }

        try
        {
            if (await account.GetStandingAsync(target) is { IsOwner: true, IsShared: false })
            {
                _cleared.Add(source);
                return true;
            }

            left.Hold = new Hold(Failure: null);
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            left.Hold = new Hold(AccountText.Describe(exception)); // The server did not say whose the vault is.
        }

        return false;
    }

    private async Task MoveAsync(Content content, ObjectId target, Left left, bool isRetry, bool isSecond = false)
    {
        var source = content.Vault.Id;
        var items = LocalItems.For(content.Snapshot, target);
        var before = await account.GetArrivalAsync(target, IdsOf(items, source));
        if (isRetry && before.Refused.Count > 0)
        {
            if (!await ClearAsync(target, source, left))
            {
                return;
            }

            // Sent again, it is judged by what the server says now. Still marked, one that was edited there would never count as there.
            var again = items.Select(item => item.Id).Where(id => before.Refused.Contains(journal.Find(source)!.IdOf(id))).ToList();
            journal.Update(source, entry => entry.Refused.ExceptWith(again.Select(id => id.ToString())));
            await account.SendAgainAsync(target, before.Refused);
        }

        var there = await account.GetSnapshotAsync(target);
        foreach (var item in items)
        {
            var entry = journal.Find(source)!;
            if (!content.Versions.TryGetValue(item.Id, out var version) || entry.HasArrived(item.Id, version)
                || _failures.ContainsKey(item.Id) || !NeedsCopy(item, version, entry, there, before, isRetry))
            {
                continue;
            }

            var shown = before.Versions.GetValueOrDefault(entry.IdOf(item.Id));
            switch (FindPlace(item, target, entry, there, before))
            {
                case Place.IsThere:
                    journal.Update(source, one => one.Wrote(item.Id, version, shown));
                    continue;
                case Place.StaysAsItIs:
                    journal.Update(source, one => one.Arrived[item.Id.ToString()] = version);
                    continue;
                case Place.Taken:
                    // Before it is saved: a quit in between does not make another one.
                    journal.Update(source, one => one.Copies[item.Id.ToString()] = ItemId.NewId());
                    shown = null;
                    break;
                case Place.Unknown:
                    continue;
            }

            if (!await AddAsync(item, version, shown, target, source, left))
            {
                return;
            }
        }

        if (!await MoveTagsAsync(content.Snapshot.Tags, there.Tags, target, source, left))
        {
            return;
        }

        if (await CheckAsync(content, items, target, left) && !isSecond)
        {
            left.Reset();
            await MoveAsync(content, target, left, isRetry: false, isSecond: true);
        }
    }

    private bool NeedsCopy(
        VaultItem item, string version, MoveJournal.Entry entry, VaultSnapshot there, ArrivalReport before, bool isRetry)
    {
        if (!entry.HasCopied(item.Id, version))
        {
            return true;
        }

        // Refused and then discarded: the server may still have the version before.
        var id = entry.IdOf(item.Id);
        var isDiscarded = isRetry && entry.Refused.Contains(item.Id.ToString()) && !IsLeft(before, id)
            && !LocalItems.IsSame(item, there.Items.GetValueOrDefault(id), entry);
        return (before.Missing.Contains(id) || isDiscarded) && _copiedNow.GetValueOrDefault(item.Id) != version;
    }

    private Place FindPlace(VaultItem item, ObjectId target, MoveJournal.Entry entry, VaultSnapshot there, ArrivalReport before)
    {
        var id = entry.IdOf(item.Id);
        var shown = before.Versions.GetValueOrDefault(id);
        var present = there.Items.GetValueOrDefault(id);
        if (entry.HasWritten(item.Id, shown))
        {
            return Place.Free;
        }

        if (shown is null && present is null)
        {
            if (!entry.Arrived.ContainsKey(item.Id.ToString()) && _made.Contains(target))
            {
                return Place.Free;
            }

            if (IsLeft(before, id))
            {
                return before.Missing.Contains(id) ? Place.Free : Place.Unknown;
            }
        }

        // A host key that was replaced or removed in the account must not be trusted again. Anything else was changed or deleted
        // there, or does not open.
        return LocalItems.IsSame(item, present, entry) ? Place.IsThere : item is KnownHost ? Place.StaysAsItIs : Place.Taken;
    }

    /// <summary>False when the target may not be written to.</summary>
    private async Task<bool> AddAsync(VaultItem item, string version, string? shown, ObjectId target, ObjectId source, Left left)
    {
        if (!await ClearAsync(target, source, left))
        {
            return false;
        }

        try
        {
            // null: it was changed in the account just now. The next pass looks at it again.
            if (await account.AddAsync(LocalItems.Place(item, journal.Find(source)!), shown) is { } added)
            {
                _copiedNow[item.Id] = version;
                journal.Update(source, entry => entry.Wrote(item.Id, version, added));
            }
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            _failures[item.Id] = AccountText.Describe(exception);
        }

        return true;
    }

    /// <summary>False when the target may not be written to.</summary>
    private async Task<bool> MoveTagsAsync(IEnumerable<string> tags, ValueList<string> there, ObjectId target, ObjectId source, Left left)
    {
        foreach (var tag in tags.Where(tag => !journal.Find(source)!.Tags.Contains(tag)))
        {
            if (!there.Contains(tag))
            {
                if (!_made.Contains(target) && !account.IsUpToDate(target))
                {
                    left.IsWaiting = true; // Nothing is saved into a vault that was not pulled.
                    continue;
                }

                if (!_tagsNow.Add((source, tag)))
                {
                    left.Add("#" + tag);
                    continue;
                }

                if (!await ClearAsync(target, source, left))
                {
                    return false;
                }

                try
                {
                    await account.AddTagAsync(tag, target);
                }
                catch (Exception exception) when (exception is not OutOfMemoryException)
                {
                    left.Add("#" + tag, AccountText.Describe(exception));
                    continue;
                }
            }

            journal.Update(source, entry => entry.Tags.Add(tag));
        }

        return true;
    }

    /// <summary>
    /// Notes what the server took, and what is left. True when the account has something else under the id of an item that was
    /// copied: somebody was faster, or the copy was lost before it was sent and an earlier one is there.
    /// </summary>
    private async Task<bool> CheckAsync(Content content, IReadOnlyList<VaultItem> items, ObjectId target, Left left)
    {
        var isOvertaken = false;
        var source = content.Vault.Id;
        var ids = IdsOf(items, source);
        var report = await account.GetArrivalAsync(target, ids);
        var there = await account.GetSnapshotAsync(target);
        foreach (var item in items)
        {
            var entry = journal.Find(source)!;
            if (!content.Versions.TryGetValue(item.Id, out var version) || entry.HasArrived(item.Id, version))
            {
                continue;
            }

            var id = entry.IdOf(item.Id);
            var isAsWritten = LocalItems.IsSame(item, there.Items.GetValueOrDefault(id), entry);
            if (_failures.TryGetValue(item.Id, out var failure))
            {
                left.Add(SharingText.TitleOf(item), failure);
            }
            else if (!entry.HasCopied(item.Id, version) || report.Waiting.Contains(id))
            {
                left.IsWaiting = true;
            }
            else if (report.Refused.Contains(id))
            {
                journal.Update(source, one => one.Refused.Add(item.Id.ToString()));
                left.Add(SharingText.TitleOf(item));
            }
            else if (report.Missing.Contains(id) || (entry.Refused.Contains(item.Id.ToString()) && !isAsWritten))
            {
                left.Add(SharingText.TitleOf(item));
            }
            else if (!isAsWritten && !entry.HasLastWritten(item.Id, report.Versions.GetValueOrDefault(id)))
            {
                journal.Update(source, one => one.Copied.Remove(item.Id.ToString()));
                left.IsWaiting = true;
                isOvertaken = true;
            }
            else
            {
                journal.Update(source, one =>
                {
                    one.Arrived[item.Id.ToString()] = version;
                    one.Refused.Remove(item.Id.ToString());
                });
            }
        }

        // The rest of the report is the vault's list of tags.
        if (content.Snapshot.Tags.Count > 0)
        {
            if (report.Refused.Except(ids).Any())
            {
                left.Add("Tags");
            }

            left.IsWaiting |= report.Waiting.Except(ids).Any();
        }

        return isOvertaken;
    }

    /// <summary>Their ids in the account.</summary>
    private List<ItemId> IdsOf(IEnumerable<VaultItem> items, ObjectId source)
    {
        var entry = journal.Find(source)!;
        return [.. items.Select(item => entry.IdOf(item.Id))];
    }

    private static bool IsLeft(ArrivalReport report, ItemId id) =>
        report.Waiting.Contains(id) || report.Refused.Contains(id) || report.Missing.Contains(id);

    /// <summary>A vault of this PC.</summary>
    /// <param name="Vault">The vault.</param>
    /// <param name="Snapshot">What is in it.</param>
    /// <param name="Versions">Of the items that move, without the list of tags.</param>
    private sealed record Content(Vault Vault, VaultSnapshot Snapshot, IReadOnlyDictionary<ItemId, string> Versions);

    /// <summary>The target may not be written to.</summary>
    /// <param name="Failure">The server did not say whose it is; <c>null</c>: it is shared, or someone else's.</param>
    private sealed record Hold(string? Failure);

    /// <summary>What did not arrive in a pass.</summary>
    private sealed class Left
    {
        internal List<string> Names { get; } = [];

        internal string? Reason { get; private set; }

        internal bool IsWaiting { get; set; }

        internal Hold? Hold { get; set; }

        internal void Add(string name, string? reason = null)
        {
            Names.Add(name);
            Reason ??= reason;
        }

        internal void Add(Left other)
        {
            Names.AddRange(other.Names);
            Reason ??= other.Reason;
            IsWaiting |= other.IsWaiting;
        }

        internal void Reset()
        {
            Names.Clear();
            (Reason, IsWaiting) = (null, false);
        }
    }
}
