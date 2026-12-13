import Foundation

extension APIError: LocalizedError {
    /// A sentence the UI can show as is (English). The server's `message` is a fallback only.
    public var errorDescription: String? {
        switch code {
        case .validationError: "The request was not valid."
        case .unauthorized, .invalidSession: "Your session has ended. Sign in again."
        case .sessionExpired: "Your session expired. Sign in again."
        case .invalidCredentials: "Wrong email or password."
        case .refreshRace: "Your session was refreshed elsewhere. Try again."
        case .registrationClosed: "Creating accounts is turned off on this server."
        case .emailTaken: "An account with this email already exists."
        case .wrongPassword: "The current password is wrong."
        case .forbidden: "You are not allowed to do that."
        case .ownerOnly: "Only the vault owner can do that."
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
        case .alreadyMember: "This person is already a member or already invited."
        case .userNotFound: "There is no account with that email."
        case .inviteState: "The invitation changed in the meantime. Start again."
        case .inviteExpired: "The invitation expired."
        case .versionConflict: "This item changed on another device. Your change will be merged."
        case .keyVersionMismatch: "The vault was re-keyed. Your change will be re-encrypted and sent again."
        case .rotationMismatch: "The vault changed while its keys were being rotated. Trying again."
        case .limitExceeded: "This vault has reached its item limit."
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
        case .transport: "Cannot reach the server. Check your connection."
        }
    }
}
