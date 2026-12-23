using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>
/// One vault in memory: the only place its keys and its plaintext are.
/// </summary>
/// <remarks>
/// Written under the repository's lock. The network round is the only writer of everything but <see cref="Snapshot"/>, so it
/// may read those members without the lock.
/// </remarks>
internal sealed class VaultRuntime(ApiVault info, int position) : IDisposable
{
    internal ApiVault Info { get; set; } = info;

    internal int Position { get; set; } = position;

    internal long Cursor { get; set; }

    /// <summary>The newest grant this device ever opened (§6.4): never goes back.</summary>
    internal long LocalMaxKeyVersion { get; set; }

    internal Dictionary<long, VaultKey> Keys { get; } = [];

    internal VaultSnapshot Snapshot { get; set; } = VaultSnapshot.Empty(info.ToModel());

    internal VaultPhase Phase { get; set; } = VaultPhase.Syncing;

    internal DateTimeOffset? LastSyncedAt { get; set; }

    /// <summary>This user left, was removed, or the vault was deleted. It stays for the changes kept from it.</summary>
    internal bool IsRemoved { get; set; }

    /// <summary>The <see cref="OldestVisibleKeyVersion"/> of <see cref="Snapshot"/>.</summary>
    internal long? BuiltFor { get; set; }

    internal ObjectId Id => Info.Id;

    internal VaultKey? CurrentKey => Keys.GetValueOrDefault(LocalMaxKeyVersion);

    internal bool IsOwner => Info.Me.Role == ApiRole.Owner;

    /// <summary>May grant, rotate and change access.</summary>
    internal bool CanManage => !IsRemoved && Info.Me.State == ApiMemberState.Active && Info.Me.Role.IsManagerOrAbove();

    internal bool HasCurrentKey => CurrentKey?.KeyVersion == Info.KeyVersion;

    internal bool IsReadOnly => IsRemoved || !Info.Me.Role.CanWrite() || Phase.IsBlocked || Phase.Kind == VaultPhaseKind.WaitingForKey
        || CurrentKey is null;

    /// <summary>
    /// Items under an older key are stale and hidden (§8.4), except while this device catches up with a newer key: then the
    /// ones it accepted before stay visible. <c>null</c> shows nothing: a pending member has no access.
    /// </summary>
    internal long? OldestVisibleKeyVersion =>
        IsRemoved || Info.Me.State == ApiMemberState.Pending ? null
        : Phase.Kind == VaultPhaseKind.WaitingForKey || Cursor < Info.ChangeSeq ? Protocol.MinKeyVersion
        : Math.Max(Info.KeyVersion, LocalMaxKeyVersion);

    public void Dispose()
    {
        foreach (var key in Keys.Values)
        {
            key.Dispose();
        }
    }
}
