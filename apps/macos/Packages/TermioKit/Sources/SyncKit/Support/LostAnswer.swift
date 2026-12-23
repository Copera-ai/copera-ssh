import APIKit

/// What a failed call says about the server. A write that ended without an answer may have been
/// applied (`docs/E2E.md` §5.4, `docs/E2E-vaults.md` §8.5).
enum LostAnswer {
    /// The server did not apply the call: it refused it, or never received it.
    static func isSettled(_ error: any Error) -> Bool {
        switch error {
        case let refusal as APIError: refusal.status < 500 // A gateway may answer 5xx for a request that went through.
        case is CoperaOAuthError: true // No token, so no request.
        case APIClientError.notSignedIn, APIClientError.notConfigured, APIClientError.unreachable: true
        default: false
        }
    }
}
