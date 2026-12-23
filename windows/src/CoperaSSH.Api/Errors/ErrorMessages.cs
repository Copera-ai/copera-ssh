using CoperaSSH.Core;

namespace CoperaSSH.Api;

/// <summary>What the user reads when a call fails. The server's own text is only the last resort.</summary>
internal static class ErrorMessages
{
    internal static string For(ApiException error) => error.Code switch
    {
        ApiErrorCode.ValidationError => "The request was not valid.",
        ApiErrorCode.Unauthorized => "Your session has ended. Sign in again.",
        ApiErrorCode.Forbidden => "You are not allowed to do that.",
        ApiErrorCode.FeatureDisabled => $"{AppBrand.Name} is not enabled for this workspace. Ask a workspace admin.",
        ApiErrorCode.DeviceNotRegistered => "This PC is not registered yet. Sign in again.",
        ApiErrorCode.PayloadTooLarge => "This change is too large to sync.",
        ApiErrorCode.OwnerOnly => "Only the vault owner can do that.",
        ApiErrorCode.ManagerOnly => "Only the vault owner or a manager can do that.",
        ApiErrorCode.PendingMember => "You do not have access to this vault yet. An owner or manager needs to open the app.",
        ApiErrorCode.InvalidPrincipal => "That person or team cannot be added to this vault.",
        ApiErrorCode.MemberState => "That member changed in the meantime. Refresh and try again.",
        ApiErrorCode.RotationPending => "The vault keys are being rotated. Try again in a moment.",
        ApiErrorCode.TeamMember => "You are a member through a team. Leave the team in Copera, or ask a manager.",
        ApiErrorCode.OwnerCannotLeave => "The owner cannot leave. Transfer ownership or delete the vault instead.",
        ApiErrorCode.VerificationOpen => "A verification with this person is already in progress.",
        ApiErrorCode.VerificationState => "The verification changed in the meantime. Start again.",
        ApiErrorCode.VerificationExpired => "The verification expired.",
        ApiErrorCode.ReadOnly => "You can only view this vault.",
        ApiErrorCode.NotFound => "It no longer exists, or you no longer have access to it.",
        ApiErrorCode.RateLimited when error.RetryAfter is { } wait =>
            $"Too many attempts. Try again in {(int)Math.Ceiling(wait.TotalSeconds)} seconds.",
        ApiErrorCode.RateLimited => "Too many attempts. Try again later.",
        ApiErrorCode.InvalidKeyProof => "This device's keys were not accepted. Sign out and sign in again.",
        ApiErrorCode.KeysExist => "This account already has encryption keys.",
        ApiErrorCode.KeysNotSetUp => "That account has not finished setting up encryption yet.",
        ApiErrorCode.InvalidKey => "A key sent to the server was not valid.",
        ApiErrorCode.PairingState => "This approval request is no longer waiting for that step. Start again.",
        ApiErrorCode.PairingExpired => "The approval request expired. Start again.",
        ApiErrorCode.CommitmentMismatch => "The verification failed, so someone may be intercepting it. Start again.",
        ApiErrorCode.VaultExists => "A vault with this id already exists.",
        ApiErrorCode.PersonalVaultExists => "You already have a personal vault.",
        ApiErrorCode.PersonalVault => "Personal vaults cannot be shared.",
        ApiErrorCode.InvalidGrant => "The vault key could not be shared. Try again.",
        ApiErrorCode.VersionConflict => "This item changed on another device. Your change will be merged.",
        ApiErrorCode.KeyVersionMismatch => "The vault was re-keyed. Your change will be re-encrypted and sent again.",
        ApiErrorCode.RotationMismatch => "The vault changed while its keys were being rotated. Trying again.",
        ApiErrorCode.LimitExceeded => error.Limit switch
        {
            "bytes" => "This vault has reached its size limit.",
            "access" => "This vault has reached its limit of people and teams.",
            "vaults" => "You own the maximum number of shared vaults. Delete one or make someone else its owner first.",
            "rows" => "This vault has reached its maximum number of items. Move some items to another vault first.",
            _ => "This vault has reached its item limit.",
        },
        ApiErrorCode.WriteConflict => "The server is busy. Try again in a moment.",
        _ => string.IsNullOrEmpty(error.ServerMessage) ? $"The server returned an error ({error.Status})." : error.ServerMessage,
    };

    internal static string For(ApiClientError error) => error switch
    {
        ApiClientError.NotConfigured => "No server is configured for this app.",
        ApiClientError.NotSignedIn => "You are signed out. Sign in again.",
        ApiClientError.InvalidResponse => "The server sent a response this app does not understand.",
        _ => "Cannot reach the server. Check your connection.",
    };

    internal static string For(SignInException error) => error.Error switch
    {
        SignInError.GrantRevoked => "You were signed out of Copera. Sign in again.",
        SignInError.Denied when error.Detail == "access_denied" => "Sign-in was cancelled in the browser.",
        SignInError.Denied => "Copera did not complete the sign-in. Try again.",
        SignInError.TimedOut => "Sign-in timed out waiting for the browser. Try again.",
        SignInError.BrowserUnavailable => "Could not open the browser to sign in.",
        SignInError.ListenerFailed => "Could not prepare the sign-in. Try again.",
        SignInError.Transport => "Cannot reach Copera. Check your connection.",
        _ => "Copera could not complete the sign-in. Try again.",
    };
}
