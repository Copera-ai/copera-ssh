namespace CoperaSSH.Sync;

public enum LocalVaultError
{
    /// <summary>There are vaults but no key for them: another Windows user, or a restored backup.</summary>
    KeyMissing,

    /// <summary>The key does not open the vaults.</summary>
    KeyMismatch,

    /// <summary>The file could not be read.</summary>
    Unreadable,
}

/// <summary>
/// The vaults of this PC could not be opened. Nothing is ever deleted because of it: only the user may ask to start over
/// (<see cref="LocalVaultRepository.DeleteStore"/>).
/// </summary>
public sealed class LocalVaultException(LocalVaultError error, Exception? innerException = null) : Exception(null, innerException)
{
    public LocalVaultError Error { get; } = error;

    public override string Message => Error switch
    {
        LocalVaultError.KeyMissing => "The key that protects the vaults on this PC is missing, so they cannot be opened.",
        LocalVaultError.KeyMismatch => "The vaults on this PC cannot be opened with this PC's key.",
        _ => "The vaults on this PC could not be read.",
    };
}
