using CoperaSSH.Ssh;

namespace CoperaSSH.Desktop;

public sealed record FailureText(string Title, string Detail);

/// <summary>What a question looks like. Texts of the server are plain text, never markup.</summary>
public sealed record PromptText(string Title, string Field, string Action)
{
    public string Message { get; init; } = "";

    public string Error { get; init; } = "";

    /// <summary>Hide what is typed.</summary>
    public bool IsSecret { get; init; } = true;
}

/// <summary>The app's own words for questions and failures of a connection. Secrets never appear here.</summary>
public static class ConnectionText
{
    public static PromptText For(AuthPrompt prompt) => prompt switch
    {
        AuthPrompt.Password password => new PromptText($"Password for {password.User}@{password.Host}", "Password", "Continue")
        {
            Error = prompt.IsRetry ? "That password did not work. Try again." : "",
        },
        AuthPrompt.Passphrase passphrase => new PromptText("Unlock key", "Passphrase", "Unlock")
        {
            Message = $"Enter the passphrase for “{passphrase.KeyLabel}”.",
            Error = prompt.IsRetry ? "Wrong passphrase. Try again." : "",
        },
        AuthPrompt.KeyboardInteractive question => new PromptText($"{question.User}@{question.Host} asks", "Answer", "Continue")
        {
            Message = string.Join("\n", new[] { question.Instruction, question.Text }.Select(text => text.Trim()).Where(text => text.Length > 0)),
            Error = prompt.IsRetry ? "The server did not accept that answer. Try again." : "",
            IsSecret = !question.Echo,
        },
        _ => throw new ArgumentOutOfRangeException(nameof(prompt)),
    };

    public static FailureText For(SshFailure failure) => failure switch
    {
        SshFailure.Dns dns => new("Address not found", $"{dns.Host} could not be resolved. Check the address in the host settings."),
        SshFailure.Refused refused => new("Connection refused", $"{refused.Host} is not accepting SSH connections on port {refused.Port}."),
        SshFailure.Unreachable unreachable => new("Host unreachable", unreachable.Reason),
        SshFailure.Timeout => new("Connection timed out", "The server did not answer in time."),
        SshFailure.AuthFailed failed => new(
            "Authentication failed",
            "The server rejected the credentials." + (failed.Methods.Count == 0 ? "" : $" It accepts: {string.Join(", ", failed.Methods)}.")),
        SshFailure.HostKeyChanged changed => new("Host key changed", $"The key presented by {changed.Change.Host} is not the one you trusted before."),
        SshFailure.HostKeyRejected => new("Host key not trusted", "The connection was stopped before signing in."),
        SshFailure.Negotiation negotiation => new(
            $"No common {negotiation.What}",
            (negotiation.Offer.Count == 0 ? "" : $"The server only offers {string.Join(", ", negotiation.Offer)}. ") + "Older servers need legacy algorithms enabled."),
        SshFailure.ClosedByRemote => new("Connection closed", "The server closed the connection."),
        SshFailure.KeepaliveTimeout => new("Server stopped responding", "No answer to keepalive messages."),
        SshFailure.Cancelled => new("Cancelled", "The connection was cancelled."),
        SshFailure.Setup setup => new("Could not start the connection", setup.Reason),
        _ => new("Connection failed", failure.Description),
    };
}
