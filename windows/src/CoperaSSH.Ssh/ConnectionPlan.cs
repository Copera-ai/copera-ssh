using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Keys;

namespace CoperaSSH.Ssh;

public enum ConnectionProblem
{
    /// <summary>No user name anywhere in the host's chain: ask for one.</summary>
    MissingUsername,

    /// <summary>The key's text cannot be read.</summary>
    UnreadableKey,
}

/// <summary>Something to fix or ask before connecting. The message is fit for the user.</summary>
public sealed class ConnectionPlanException : Exception
{
    internal ConnectionPlanException(ConnectionProblem problem, string message, Exception? inner = null)
        : base(message, inner) => Problem = problem;

    public ConnectionProblem Problem { get; }
}

/// <summary>
/// What one connection uses, resolved from the vault (host, then groups, then defaults) or from quick connect. Holds
/// secrets: never logged.
/// </summary>
public sealed record ConnectionPlan
{
    /// <summary>The item field of the per-host toggle, kept in the host's extras.</summary>
    public const string LegacyAlgorithmsField = "legacyAlgorithms";

    public required string Address { get; init; }

    public int Port { get; init; } = EffectiveConfig.DefaultPort;

    public string? Username { get; init; }

    public string? Password { get; init; }

    public KeyItem? Key { get; init; }

    public string? StartupCommand { get; init; }

    public bool LegacyAlgorithms { get; init; }

    /// <summary>The host's vault, where newly trusted keys belong. <c>null</c> for quick connect.</summary>
    public ObjectId? VaultId { get; init; }

    /// <summary>For titles: <c>host</c>, or <c>[host]:port</c>.</summary>
    public string Endpoint => HostKeys.DisplayName(Address, Port);

    public static ConnectionPlan ForHost(Host host, VaultSnapshot snapshot)
    {
        ArgumentNullException.ThrowIfNull(host);
        ArgumentNullException.ThrowIfNull(snapshot);
        var config = ConfigResolver.Resolve(host, snapshot);
        return new ConnectionPlan
        {
            Address = host.Address.Trim(),
            Port = config.Port,
            Username = config.Username,
            Password = config.Password,
            Key = snapshot.Find<KeyItem>(config.KeyId),
            StartupCommand = host.StartupCommand.NonBlank(),
            LegacyAlgorithms = host.Extras[LegacyAlgorithmsField]?.AsBool() ?? false,
            VaultId = host.VaultId,
        };
    }

    public static ConnectionPlan ForQuickConnect(QuickConnectTarget target)
    {
        ArgumentNullException.ThrowIfNull(target);
        return new ConnectionPlan
        {
            Address = target.Address,
            Port = target.Port ?? EffectiveConfig.DefaultPort,
            Username = target.Username.NonBlank(),
        };
    }

    /// <exception cref="ConnectionPlanException">Something must be fixed or asked first.</exception>
    public ConnectionRequest CreateRequest(IPromptResponder prompts, Keepalive? keepalive = null, TerminalSize? terminal = null) => new()
    {
        Host = Address,
        Port = Port,
        Username = Username.NonBlank()
            ?? throw new ConnectionPlanException(ConnectionProblem.MissingUsername, "This host has no user name"),
        Password = string.IsNullOrEmpty(Password) ? null : Password,
        Identity = CreateIdentity(),
        StartupCommand = StartupCommand,
        LegacyAlgorithms = LegacyAlgorithms,
        Keepalive = keepalive ?? Keepalive.Default,
        Terminal = terminal ?? new TerminalSize(),
        Prompts = prompts,
    };

    public override string ToString() => $"ConnectionPlan({Endpoint})";

    private SshIdentity? CreateIdentity()
    {
        if (Key?.PrivateKey.NonBlank() is null)
        {
            return null;
        }

        try
        {
            return SshIdentity.FromKey(Key);
        }
        catch (SshKeyException exception)
        {
            throw new ConnectionPlanException(
                ConnectionProblem.UnreadableKey, $"The key {Key.Label} could not be read. {exception.Message}", exception);
        }
    }
}
