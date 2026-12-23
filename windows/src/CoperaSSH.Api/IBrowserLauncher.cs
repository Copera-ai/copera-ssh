namespace CoperaSSH.Api;

/// <summary>Opens the sign-in page in the user's browser.</summary>
public interface IBrowserLauncher
{
    /// <summary>False when no browser could be opened.</summary>
    Task<bool> OpenAsync(Uri url);
}
