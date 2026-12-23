import Foundation
import Synchronization

/// Watches one request that carries credentials: it never follows a redirect to another endpoint
/// (the request then ends with the 3xx answer), and it knows whether anything was sent.
final class RequestGuard: NSObject, URLSessionTaskDelegate, Sendable {
    private let sentAnything = Mutex(false)

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        // URLSession may repeat a request whose connection dropped: every try counts.
        if metrics.transactionMetrics.contains(where: { $0.requestStartDate != nil }) { sentAnything.withLock { $0 = true } }
    }

    /// True when the request surely never reached the server.
    func neverReached(_ error: URLError) -> Bool {
        guard !sentAnything.withLock({ $0 }) else { return false }
        switch error.code {
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .notConnectedToInternet, .internationalRoamingOff,
             .callIsActive, .dataNotAllowed, .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .appTransportSecurityRequiresSecureConnection:
            return true
        default:
            return false
        }
    }
}
