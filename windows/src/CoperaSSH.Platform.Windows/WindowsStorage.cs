using System.Runtime.Versioning;
using CoperaSSH.Api;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Platform.Windows;

/// <summary>
/// Where the account and the vaults of this PC are, inside the data folder of the app. Make one at launch and share it.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class WindowsStorage
{
    /// <param name="dataRoot">
    /// <c>%LOCALAPPDATA%\(name) Data</c>, or the folder of a test profile inside it. Never a roaming folder.
    /// </param>
    /// <param name="log">Gets one line about where a new device key was made. Never a secret.</param>
    public WindowsStorage(string dataRoot, Action<string>? log = null)
    {
        var folder = new SecretFolder(Path.Combine(dataRoot, "keys"), new DpapiProtector());
        Tokens = new ProtectedTokenStore(folder);
        Keys = new ProtectedKeyStore(folder, log);
        LocalVaultKey = new ProtectedLocalVaultKeyStore(folder);
        AccountCacheDirectory = Path.Combine(dataRoot, "account");
        LocalVaultDirectory = Path.Combine(dataRoot, "local-vaults");
    }

    /// <summary>For <see cref="ApiClient"/>.</summary>
    public ITokenStore Tokens { get; }

    /// <summary>For <see cref="AccountSession"/>.</summary>
    public IKeyStore Keys { get; }

    /// <summary>For <see cref="LocalVaultRepository"/>.</summary>
    public ILocalVaultKeyStore LocalVaultKey { get; }

    /// <summary>For <see cref="AccountOptions"/>.</summary>
    public string AccountCacheDirectory { get; }

    /// <summary>For <see cref="LocalVaultRepository"/>.</summary>
    public string LocalVaultDirectory { get; }
}
