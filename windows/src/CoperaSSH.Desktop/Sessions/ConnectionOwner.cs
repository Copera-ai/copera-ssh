using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Ssh;

namespace CoperaSSH.Desktop;

/// <summary>What a connection needs from the app around it.</summary>
internal interface IConnectionOwner
{
    ISshTransport Transport { get; }

    VaultKnownHosts KnownHosts { get; }

    TerminalSettings Settings { get; }

    /// <summary>From the vault as it is now, so that Start over picks up edits. <c>null</c> when the host is gone.</summary>
    Task<ConnectionPlan?> PlanAsync(SessionTarget target);

    Task EditHostAsync(SessionTarget target, Func<Host, Host> edit);
}

internal static class ConnectionOwnerExtensions
{
    public static FailureText HostIsGone { get; } = new("Cannot connect", "This host is no longer in the vault.");

    /// <summary>Turns a plan into a request. <c>null</c> with a failure, or without one when the user name is missing.</summary>
    public static ConnectionRequest? Prepare(
        this IConnectionOwner owner, ConnectionPlan plan, PromptBroker prompts, TerminalSize? size, out FailureText? failure)
    {
        failure = null;
        try
        {
            var request = plan.CreateRequest(prompts, owner.Settings.ToKeepalive(), size);
            if (plan.VaultId is { } vaultId)
            {
                owner.KnownHosts.Route(plan.Address, plan.Port, vaultId);
            }

            return request;
        }
        catch (ConnectionPlanException exception) when (exception.Problem == ConnectionProblem.MissingUsername)
        {
            return null;
        }
        catch (ConnectionPlanException exception)
        {
            failure = new FailureText("The key cannot be used", exception.Message);
            return null;
        }
    }

    public static Task SaveUsernameAsync(this IConnectionOwner owner, SessionTarget target, string username) =>
        owner.EditHostAsync(target, host => host with { Username = username });

    public static Task SavePasswordAsync(this IConnectionOwner owner, SessionTarget target, string password) =>
        owner.EditHostAsync(target, host => host with { Password = password });

    public static Task SaveLegacyAlgorithmsAsync(this IConnectionOwner owner, SessionTarget target) => owner.EditHostAsync(target, host => host with
    {
        Extras = host.Extras.With(ConnectionPlan.LegacyAlgorithmsField, JsonValue.From(true)),
    });
}
