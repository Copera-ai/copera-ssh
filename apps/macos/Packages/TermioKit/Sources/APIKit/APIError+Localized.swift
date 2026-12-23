import Foundation
import TermioCore

extension APIError: LocalizedError {
    /// A sentence the UI can show as is (English). The server's `message` is a fallback only.
    public var errorDescription: String? {
        switch code {
        case .validationError: "The request was not valid."
        case .unauthorized: "Your session has ended. Sign in again."
        case .forbidden: "You are not allowed to do that."
        case .featureDisabled: "\(AppBrand.displayName()) is not enabled for this workspace. Ask a workspace admin."
        case .deviceNotRegistered: "This Mac is not registered yet. Sign in again."
        case .payloadTooLarge: "This change is too large to sync."
        case .ownerOnly: "Only the vault owner can do that."
        case .managerOnly: "Only the vault owner or a manager can do that."
        case .pendingMember: "You do not have access to this vault yet. An owner or manager needs to open the app."
        case .invalidPrincipal: "That person or team cannot be added to this vault."
        case .memberState: "That member changed in the meantime. Refresh and try again."
        case .rotationPending: "The vault keys are being rotated. Try again in a moment."
        case .teamMember: "You are a member through a team. Leave the team in Copera, or ask a manager."
        case .ownerCannotLeave: "The owner cannot leave. Transfer ownership or delete the vault instead."
        case .verificationOpen: "A verification with this person is already in progress."
        case .verificationState: "The verification changed in the meantime. Start again."
        case .verificationExpired: "The verification expired."
        case .readOnly: "You can only view this vault."
        case .notFound: "It no longer exists, or you no longer have access to it."
        case .rateLimited: retryAfter.map { "Too many attempts. Try again in \(Int($0.rounded(.up))) seconds." }
            ?? "Too many attempts. Try again later."
        case .invalidKeyProof: "This device's keys were not accepted. Sign out and sign in again."
        case .keysExist: "This account already has encryption keys."
        case .keysNotSetUp: "That account has not finished setting up encryption yet."
        case .invalidKey: "A key sent to the server was not valid."
        case .pairingState: "This approval request is no longer waiting for that step. Start again."
        case .pairingExpired: "The approval request expired. Start again."
        case .commitmentMismatch: "The verification failed, so someone may be intercepting it. Start again."
        case .vaultExists: "A vault with this id already exists."
        case .personalVaultExists: "You already have a personal vault."
        case .personalVault: "Personal vaults cannot be shared."
        case .invalidGrant: "The vault key could not be shared. Try again."
        case .versionConflict: "This item changed on another device. Your change will be merged."
        case .keyVersionMismatch: "The vault was re-keyed. Your change will be re-encrypted and sent again."
        case .rotationMismatch: "The vault changed while its keys were being rotated. Trying again."
        case .limitExceeded:
            switch limit {
            case "bytes": "This vault has reached its size limit."
            case "access": "This vault has reached its limit of people and teams."
            case "vaults": "You own the maximum number of shared vaults. Delete one or make someone else its owner first."
            case "rows": "This vault has reached its maximum number of items. Move some items to another vault first."
            default: "This vault has reached its item limit."
            }
        case .writeConflict: "The server is busy. Try again in a moment."
        case .unknown: message.isEmpty ? "The server returned an error (\(status))." : message
        }
    }
}

extension APIClientError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notConfigured: "No server is configured for this app."
        case .notSignedIn: "You are signed out. Sign in again."
        case .invalidResponse: "The server sent a response this app does not understand."
        case .unreachable, .transport: "Cannot reach the server. Check your connection."
        }
    }
}

extension CoperaOAuthError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .grantRevoked: "You were signed out of Copera. Sign in again."
        case let .denied(error) where error == "access_denied": "Sign-in was cancelled in the browser."
        case .denied: "Copera did not complete the sign-in. Try again."
        case .timedOut: "Sign-in timed out waiting for the browser. Try again."
        case .browserUnavailable: "Could not open the browser to sign in."
        case .listenerFailed: "Could not prepare the sign-in. Try again."
        case .http, .invalidResponse: "Copera could not complete the sign-in. Try again."
        case .transport: "Cannot reach Copera. Check your connection."
        }
    }
}
