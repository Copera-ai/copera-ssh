namespace CoperaSSH.Updates;

/// <summary>The feed is not one of ours: its signature is missing or wrong, or it is not a feed for this app.</summary>
internal sealed class FeedNotTrustedException(string message) : Exception(message);

/// <summary>A genuine feed in a format this version does not know.</summary>
internal sealed class FeedTooNewException(string message) : Exception(message);

/// <summary>The package on disk is not what the signed feed describes. It must not be installed.</summary>
internal sealed class UpdateRejectedException(string message) : Exception(message);

/// <summary>There is no signed feed to compare the package with yet. A check that reaches the feed solves it.</summary>
internal sealed class NoSignedFeedException() : Exception("No signed feed yet.");
