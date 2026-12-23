using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

/// <summary>Words for sharing (docs/E2E-vaults.md §7 and §9).</summary>
public static class SharingText
{
    public const string Mismatch =
        "Different codes mean someone may be intercepting the verification. A new round was started: compare the new code.";

    public static string RoleOf(ApiRole role) => role switch
    {
        ApiRole.Owner => "Owner",
        ApiRole.Manager => "Manager",
        ApiRole.Editor => "Editor",
        ApiRole.Viewer => "Viewer",
        _ => "Member",
    };

    public static string HintOf(ApiRole role) => role switch
    {
        ApiRole.Manager => "Can also add and remove people and teams, and change the vault's keys.",
        ApiRole.Viewer => "Can open hosts and connect, but cannot change anything.",
        _ => "Can add, edit and remove items.",
    };

    public static string NameOf(ApiMember member)
    {
        ArgumentNullException.ThrowIfNull(member);
        return member.Name.NonBlank() ?? member.Email;
    }

    /// <summary>"Editor · Waiting for key · through Platform".</summary>
    public static string Describe(VaultMember member)
    {
        ArgumentNullException.ThrowIfNull(member);
        var state = member switch
        {
            { KeyStatus: MemberKeyStatus.NotSetUp } => "Not set up yet",
            { KeyStatus: MemberKeyStatus.KeyChanged } => "Security key changed",
            { Member.State: ApiMemberState.Pending } => "Waiting for key",
            _ => "Active",
        };
        var teams = member.Member.Sources.Where(source => source.PrincipalType == ApiPrincipalType.Team).Select(source => source.Name).ToList();
        var parts = new List<string> { RoleOf(member.Member.Role), state };
        if (teams.Count > 0)
        {
            parts.Add($"through {string.Join(", ", teams)}");
        }

        return string.Join(" · ", parts);
    }

    /// <summary>What this PC knows about their key; <c>null</c> when the state already says it.</summary>
    public static string? BadgeOf(MemberKeyStatus status) => status switch
    {
        MemberKeyStatus.Me => "You",
        MemberKeyStatus.Verified => "Verified",
        MemberKeyStatus.Unverified => "Not verified",
        _ => null,
    };

    public static string Describe(ApiAccessEntry entry)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return entry.PrincipalType == ApiPrincipalType.Team ? $"Team · {People(entry.MemberCount ?? 0)}" : "Person";
    }

    public static string People(int count) => count == 1 ? "1 person" : $"{count} people";

    public static string RemoveAccess(ApiAccessEntry entry)
    {
        ArgumentNullException.ThrowIfNull(entry);
        var who = entry.PrincipalType == ApiPrincipalType.Team ? $"Everyone in {entry.Name}" : entry.Name;
        return $"{who} will lose access to new changes. They may have kept copies of passwords and keys they could already see, so change "
            + "those on your servers.";
    }

    public static string EndOf(ApiVerificationStatus status) => status switch
    {
        ApiVerificationStatus.Declined => "The verification was declined.",
        ApiVerificationStatus.Cancelled => "The verification was cancelled.",
        ApiVerificationStatus.Expired => "The verification expired. Start a new one from Sharing.",
        _ => "The verification is no longer open.",
    };

    // Changes that wait for a person (§9.3).

    public static string Explain(OrphanedChanges held)
    {
        ArgumentNullException.ThrowIfNull(held);
        var (name, count) = (held.Vault.Name, AccountText.Count(held.Changes.Count, "change"));
        return held.LostAccess ? $"You no longer have access to {name}. {count} made on this PC never reached it."
            : !held.CanSend && held.Changes.All(change => change.Reason == OrphanReason.ReadOnly)
                ? $"You can only view {name}, so {count} made on this PC could not be saved there."
                : $"{count} made on this PC could not be saved to {name}. Nothing is lost until you discard it."
                    + (held.CanSend && RepeatedItems(held).Any() ? " Only one change of each item is sent at a time; the others stay in this list." : "");
    }

    /// <summary>Items with more than one change waiting.</summary>
    internal static IEnumerable<ItemId> RepeatedItems(OrphanedChanges held) =>
        held.Changes.Select(change => change.Item?.Id).OfType<ItemId>().GroupBy(id => id).Where(group => group.Count() > 1).Select(group => group.Key);

    /// <summary>A move between two vaults of the account that ended (docs/E2E.md §10).</summary>
    public static string MoveStopped(string source, string destination) =>
        $"Some items could not be moved to {destination}. They are still in {source}.";

    public static string Describe(OrphanedChange change)
    {
        ArgumentNullException.ThrowIfNull(change);
        var reason = change.Reason switch
        {
            OrphanReason.LostAccess => "Not sent before you lost access",
            OrphanReason.EarlierAccess => "Not sent yet",
            OrphanReason.ReadOnly => "You can only view this vault",
            OrphanReason.LimitExceeded => "This vault is full",
            OrphanReason.TooLarge => "Too large to save",
            OrphanReason.Unreadable => "The current version can't be read",
            _ => "The server did not accept it",
        };
        return change.IsDelete ? $"Deletes the item · {reason}" : reason;
    }

    public static string TitleOf(VaultItem? item) => item switch
    {
        Host host => host.DisplayName,
        HostGroup group => group.Name,
        KeyItem key => key.Label,
        KnownHost known => known.DisplayName,
        _ => "Item that can't be shown",
    };
}
