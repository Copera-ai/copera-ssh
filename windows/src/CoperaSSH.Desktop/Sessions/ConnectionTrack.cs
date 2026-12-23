using CoperaSSH.Core;
using CoperaSSH.Ssh;

namespace CoperaSSH.Desktop;

public enum TrackStep
{
    Connect,
    HostKey,
    Shell,
}

public enum TrackState
{
    Pending,
    Active,

    /// <summary>In progress, but the next move is the user's.</summary>
    Waiting,
    Done,
    Failed,
}

public sealed record TrackNode(TrackStep Step, TrackState State);

/// <summary>
/// The steps drawn on the connecting screen: connect, the host key (only when it had to be confirmed), shell.
/// </summary>
/// <param name="Nodes">Left to right.</param>
/// <param name="Fill">How much of the line is filled, 0 to 1.</param>
public sealed record ConnectionTrack(ValueList<TrackNode> Nodes, double Fill)
{
    public bool IsFailed => Nodes[0].State == TrackState.Failed;

    /// <param name="stage"><c>null</c> before the connection starts.</param>
    /// <param name="asksHostKey">An unknown host key was, or is being, confirmed in this attempt.</param>
    /// <param name="waits">A question is on screen.</param>
    /// <param name="hasFailed">It cannot even start.</param>
    public static ConnectionTrack For(SessionStage? stage, bool asksHostKey, bool waits, bool hasFailed = false)
    {
        TrackStep[] steps = asksHostKey ? [TrackStep.Connect, TrackStep.HostKey, TrackStep.Shell] : [TrackStep.Connect, TrackStep.Shell];
        var failed = hasFailed || stage is SessionStage.Failed;
        var finished = stage is SessionStage.Ready or SessionStage.Closed;
        var active = asksHostKey && stage is SessionStage.HostKey or SessionStage.Authenticating or SessionStage.Authenticated ? 1 : 0;
        var nodes = steps.Select((step, index) => new TrackNode(
            step,
            failed ? TrackState.Failed
            : finished || index < active ? TrackState.Done
            : index > active ? TrackState.Pending
            : waits ? TrackState.Waiting : TrackState.Active));
        return new ConnectionTrack([.. nodes], failed || finished ? 1 : (double)active / (steps.Length - 1));
    }
}
