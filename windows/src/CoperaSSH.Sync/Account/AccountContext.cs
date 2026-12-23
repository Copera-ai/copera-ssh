using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>The keys of the unlocked account, in memory only. The session disposes it once the repository has stopped.</summary>
internal sealed class AccountContext(ObjectId userId, ObjectId deviceId, AccountKey accountKey, IdentityKey identityKey) : IDisposable
{
    internal ObjectId UserId { get; } = userId;

    internal ObjectId DeviceId { get; } = deviceId;

    internal AccountKey AccountKey { get; } = accountKey;

    internal IdentityKey IdentityKey { get; } = identityKey;

    /// <summary>The <c>X-Key-Proof</c> of the ✱ routes. A credential: never log it.</summary>
    internal string Proof { get; } = accountKey.OwnerProofHeader;

    public void Dispose()
    {
        AccountKey.Dispose();
        IdentityKey.Dispose();
    }
}
