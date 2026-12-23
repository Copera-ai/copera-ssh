namespace CoperaSSH.Platform.Windows;

/// <summary>
/// A secret of this PC exists and cannot be read or used. It is left where it is: the cause may pass, and signing out
/// deletes it.
/// </summary>
public sealed class SecretStoreException(string? detail = null, Exception? innerException = null) : Exception(null, innerException)
{
    /// <summary>For the log. Never a secret.</summary>
    public string? Detail { get; } = detail;

    public override string Message => "The keys saved on this PC cannot be read. Try again, or sign out and sign in again.";
}
