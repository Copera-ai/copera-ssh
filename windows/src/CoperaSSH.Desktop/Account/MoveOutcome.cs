using CoperaSSH.Core;

namespace CoperaSSH.Desktop;

/// <summary>Nothing more goes into the account until the person says so.</summary>
public enum MoveQuestion
{
    /// <summary>Another account began the move.</summary>
    OfAnotherAccount,

    /// <summary>It is not known which account it was meant for.</summary>
    OfUnknownAccount,

    /// <summary>
    /// A vault that was made for the move is shared now, or belongs to someone else. <see cref="MoveProblem.Names"/>: those
    /// vaults.
    /// </summary>
    VaultChanged,
}

/// <summary>Items of this PC that did not reach the account.</summary>
/// <param name="Names">As they are called in the vault list, in the order of the vaults on this PC.</param>
/// <param name="Reason">Why, when it is not one of the refused changes the vault shows.</param>
/// <param name="Question">What the person has to decide.</param>
public sealed record MoveProblem(ValueList<string> Names, string? Reason = null, MoveQuestion? Question = null);

/// <summary>How a pass of <see cref="LocalVaultMove"/> ended.</summary>
internal abstract record MoveOutcome
{
    private MoveOutcome()
    {
    }

    /// <summary>There is nothing to move into this account.</summary>
    internal sealed record Nothing : MoveOutcome;

    /// <summary>On its way, or offline.</summary>
    internal sealed record Waiting : MoveOutcome;

    internal sealed record Stopped(MoveProblem Problem) : MoveOutcome;

    /// <summary>The server has everything: the originals may go.</summary>
    /// <param name="Items">Over every vault.</param>
    /// <param name="Vaults">The shared ones among them.</param>
    /// <param name="Copies">Items the account had another version of. It has both now.</param>
    internal sealed record Finished(int Items, int Vaults, int Copies = 0) : MoveOutcome;
}
