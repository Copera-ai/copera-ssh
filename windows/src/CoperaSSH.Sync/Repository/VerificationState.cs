using CoperaSSH.Api;

namespace CoperaSSH.Sync;

/// <summary>Where a <see cref="VerificationFlow"/> is.</summary>
public abstract record VerificationState
{
    private VerificationState()
    {
    }

    /// <summary>The flow is over.</summary>
    public virtual bool IsFinal => false;

    /// <summary>"[name] wants to verify security codes with you in [vault]": accept or decline.</summary>
    public sealed record Incoming : VerificationState;

    public sealed record WaitingForOther : VerificationState;

    /// <summary>
    /// "Compare this code with [name] over a call or in person. Only continue if it matches exactly."
    /// </summary>
    /// <param name="Code">As shown: <c>482 913</c>.</param>
    public sealed record ShowCode(string Code) : VerificationState;

    /// <summary>This side confirmed.</summary>
    public sealed record WaitingForOtherConfirm : VerificationState;

    /// <summary>
    /// "[name] is verified": this user compared the codes, here or on another device, and the pin proves it. The server alone
    /// cannot bring the flow here.
    /// </summary>
    public sealed record Completed : VerificationState
    {
        public override bool IsFinal => true;
    }

    public sealed record Failed(SyncError Error) : VerificationState
    {
        public override bool IsFinal => true;

        /// <summary>For the user.</summary>
        public string Message => SyncException.MessageFor(Error);
    }

    /// <summary>Declined, cancelled or expired.</summary>
    public sealed record Ended(ApiVerificationStatus Status) : VerificationState
    {
        public override bool IsFinal => true;
    }
}
