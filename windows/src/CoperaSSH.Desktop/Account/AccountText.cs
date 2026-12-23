using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

/// <summary>Words for the state of the account. Never a key or a token.</summary>
public static class AccountText
{
    /// <summary>Failures of our own come with a sentence for the user.</summary>
    public static string Describe(Exception exception) => exception switch
    {
        SyncException or ApiException or ApiClientException or SignInException or LocalVaultException or VaultRepositoryException =>
            exception.Message,
        _ => "Something went wrong. Try again.",
    };

    /// <summary>One line for a vault; <c>null</c> when it is synced and nothing waits.</summary>
    public static string? Describe(VaultSyncStatus status)
    {
        ArgumentNullException.ThrowIfNull(status);
        return status.Phase.Kind switch
        {
            VaultPhaseKind.Synced when status.RefusedChanges > 0 => $"{Changes(status.RefusedChanges)} not accepted",
            VaultPhaseKind.Synced when status.UnreadableItems > 0 => $"{Count(status.UnreadableItems, "item")} can't be read",
            VaultPhaseKind.Synced => status.PendingChanges > 0 ? $"{Changes(status.PendingChanges)} waiting to sync" : null,
            VaultPhaseKind.Syncing => "Syncing…",
            VaultPhaseKind.Offline => status.PendingChanges > 0 ? $"Offline, {Changes(status.PendingChanges)} will sync later" : "Offline",
            VaultPhaseKind.WaitingForKey => "Waiting for new key",
            VaultPhaseKind.WaitingForAccess => "Waiting for access",
            VaultPhaseKind.GranterKeyChanged => "Security key changed",
            VaultPhaseKind.KeyRolledBack => "This vault's key was rolled back by the server",
            VaultPhaseKind.Rotating => "Changing the vault's keys…",
            _ => $"Sync error: {status.Phase.Message}",
        };
    }

    /// <summary>What is still on this PC only.</summary>
    public static string MoveTitle(MoveProblem problem)
    {
        ArgumentNullException.ThrowIfNull(problem);
        var count = problem.Names.Count;
        return problem.Question switch
        {
            MoveQuestion.OfAnotherAccount => "Items on this PC were moving into another account",
            MoveQuestion.OfUnknownAccount => "Some vaults are still on this PC",
            MoveQuestion.VaultChanged =>
                $"{string.Join(", ", problem.Names)} {(count == 1 ? "is shared or has a new owner" : "are shared or have a new owner")}",
            _ when count == 0 => "The items on this PC are not in your account yet",
            _ => $"{Count(count, "item")} on this PC {(count == 1 ? "is" : "are")} not in your account yet",
        };
    }

    /// <summary>Which ones, why when it is known, and that they are safe.</summary>
    /// <param name="problem">What did not arrive.</param>
    /// <param name="refusal">Why the server refused them (<see cref="SharingModel.RefusalOf"/>).</param>
    /// <param name="triedAt">When "Try again" ended without success, to the second: each try has to show.</param>
    public static string MoveMessage(MoveProblem problem, string? refusal = null, DateTime? triedAt = null)
    {
        ArgumentNullException.ThrowIfNull(problem);
        const int Shown = 3;
        var names = string.Join(", ", problem.Names.Take(Shown));
        var more = problem.Names.Count > Shown ? $" and {problem.Names.Count - Shown} more" : "";
        return problem.Question switch
        {
            MoveQuestion.OfAnotherAccount => "They have not all arrived there. They are still on this PC.",
            MoveQuestion.OfUnknownAccount =>
                "Some of their items may not be in your account. Move them here to have everything on your other devices.",
            MoveQuestion.VaultChanged => "Items on this PC were moving there. Nothing more goes there until you choose.",
            _ => string.Join(' ', ((string?[])
            [
                names.Length == 0 ? null : $"{names}{more}.", problem.Reason ?? refusal,
                triedAt is { } time ? $"Tried again at {time:T}, without success." : null,
                "Nothing is deleted from this PC until everything has arrived.",
            ]).Where(part => part is not null)),
        };
    }

    public static string MoveButton(MoveProblem problem) => problem?.Question switch
    {
        MoveQuestion.OfAnotherAccount or MoveQuestion.OfUnknownAccount => "Move them here",
        MoveQuestion.VaultChanged => "Use a new vault",
        _ => "Try again",
    };

    /// <summary>The other way to go on; <c>null</c> when there is none.</summary>
    public static string? MoveAlternative(MoveProblem problem) =>
        problem?.Question == MoveQuestion.VaultChanged ? "Continue there" : null;

    /// <summary>After "Sign in to sync"; <c>null</c> when there was nothing to move.</summary>
    internal static string? DescribeMoved(MoveOutcome.Finished moved)
    {
        if (moved is { Items: 0, Vaults: 0 })
        {
            return null;
        }

        var vaults = moved.Vaults == 0 ? "" : $" and {Count(moved.Vaults, "vault")}";
        var copies = moved.Copies switch
        {
            0 => "",
            1 => " 1 had another version there and was kept as a copy.",
            var count => $" {count} had another version there and were kept as copies.",
        };
        return $"{Count(moved.Items, "item")}{vaults} moved into your account.{copies}";
    }

    /// <summary>What signing out with unsynced changes costs.</summary>
    /// <param name="keepsLocal">The vaults of this PC are still moving into the account.</param>
    internal static string DescribeSignOut(bool keepsLocal) =>
        "Signing out removes the copy on this PC, so what has not synced is lost."
        + (keepsLocal ? " What was on this PC before you signed in stays here until all of it is in your account." : "");

    internal static string Count(int count, string noun) => count == 1 ? $"1 {noun}" : $"{count} {noun}s";

    private static string Changes(int count) => Count(count, "change");
}
