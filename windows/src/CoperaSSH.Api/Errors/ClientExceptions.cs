namespace CoperaSSH.Api;

public enum ApiClientError
{
    /// <summary><see cref="ApiConfiguration.Origin"/> is <c>null</c>.</summary>
    NotConfigured,

    /// <summary>No tokens, or Copera refused the refresh token: sign in again.</summary>
    NotSignedIn,

    /// <summary>The answer does not decode.</summary>
    InvalidResponse,

    /// <summary>There was no HTTP answer.</summary>
    Transport,
}

/// <summary>A call failed without an answer from the API. The message is a sentence for the user.</summary>
public sealed class ApiClientException(ApiClientError error, string? detail = null, Exception? innerException = null)
    : Exception(null, innerException)
{
    public ApiClientError Error { get; } = error;

    /// <summary>For logs. Never holds a token, a proof or a body.</summary>
    public string? Detail { get; } = detail;

    public override string Message => ErrorMessages.For(Error);
}

public enum SignInError
{
    /// <summary>Copera refused the refresh token: this sign-in is over.</summary>
    GrantRevoked,

    /// <summary>The browser came back with an OAuth error; <see cref="SignInException.Detail"/> holds its code.</summary>
    Denied,

    /// <summary>Nobody finished in the browser in time.</summary>
    TimedOut,

    BrowserUnavailable,

    /// <summary>The loopback listener could not start.</summary>
    ListenerFailed,

    /// <summary>A token endpoint answered with <see cref="SignInException.Status"/>.</summary>
    Http,

    /// <summary>A token endpoint answered with fields this app does not understand.</summary>
    InvalidResponse,

    /// <summary>There was no HTTP answer.</summary>
    Transport,
}

/// <summary>Sign-in or token renewal failed. The message is a sentence for the user.</summary>
public sealed class SignInException(SignInError error, string? detail = null, int? status = null, Exception? innerException = null)
    : Exception(null, innerException)
{
    public SignInError Error { get; } = error;

    /// <summary>For logs: the step or the OAuth error code. Never holds a token or a body.</summary>
    public string? Detail { get; } = detail;

    public int? Status { get; } = status;

    public override string Message => ErrorMessages.For(this);
}
