using CoperaSSH.Api;

namespace CoperaSSH.Sync;

/// <summary>
/// What a failed call says about the server. A write that ended without an answer may have been applied (docs/E2E.md §5.4,
/// docs/E2E-vaults.md §8.5).
/// </summary>
internal static class LostAnswer
{
    /// <summary>The server did not apply the call: it refused it, or never received it.</summary>
    internal static bool IsSettled(Exception exception) => exception switch
    {
        ApiException refusal => refusal.Status < 500, // A gateway may answer 5xx for a request that went through.
        SignInException => true, // No token, so no request.
        ApiClientException { Error: ApiClientError.NotSignedIn or ApiClientError.NotConfigured } => true,
        ApiClientException { InnerException: HttpRequestException cause } => cause.HttpRequestError
            is HttpRequestError.NameResolutionError or HttpRequestError.ConnectionError or HttpRequestError.SecureConnectionError
            or HttpRequestError.ProxyTunnelError,
        _ => false,
    };
}
