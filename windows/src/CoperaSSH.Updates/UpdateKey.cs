namespace CoperaSSH.Updates;

/// <summary>
/// The Ed25519 key that signs the update feed: the one of the macOS app's Sparkle updates. Frozen after the first release,
/// because installed apps accept no other.
/// </summary>
internal static partial class UpdateKey
{
    public const string Release = "cZ8bgwpxKcy17RyHci2a948qYHuwy4Cr1HEDq5Fs2wk=";

#if UPDATE_TEST_KEY
    /// <summary>A rehearsal, built with <c>build.ps1 -UpdateTestKey</c>. pack.sh and publish.sh read this constant and refuse it for a release.</summary>
    public const string Current = Test;
#else
    public const string Current = Release;
#endif
}
