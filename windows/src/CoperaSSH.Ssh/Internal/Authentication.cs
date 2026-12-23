using System.Diagnostics.CodeAnalysis;
using Renci.SshNet;
using Renci.SshNet.Common;

namespace CoperaSSH.Ssh;

/// <summary>
/// The answers of one connection attempt. SSH.NET fixes the password before it connects and gives up after one failure,
/// so the steps below run its methods again and again on the same connection, asking in between.
/// </summary>
[SuppressMessage("Reliability", "CA1001", Justification = "SSH.NET may still report an error after the end; without a timer nothing is left to release.")]
internal sealed class Authentication(ConnectionRequest request, CancellationToken cancellationToken)
{
    /// <summary>As ssh's NumberOfPasswordPrompts.</summary>
    internal const int MaxAttempts = 3;

    /// <summary>Bounds one keyboard-interactive exchange, which includes the user's typing.</summary>
    private static readonly TimeSpan InteractiveTimeout = TimeSpan.FromMinutes(10);

    private readonly HashSet<string> _seen = [];

    /// <summary>Cancelled when nobody waits for an answer any more: the user or the server ended the connection.</summary>
    private readonly CancellationTokenSource _over = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);

    private bool _storedPasswordUsed;

    /// <summary>The live session, known from the first method that runs. SSH.NET gives no other public way to it.</summary>
    internal Session? Session { get; private set; }

    /// <summary>What the server said it accepts after the last failure.</summary>
    internal IReadOnlyList<string> ServerMethods { get; private set; } = [];

    /// <summary>Called with the name of each method as it starts.</summary>
    internal Action<string>? Started { get; init; }

    internal AuthenticationMethod[] CreateMethods(IPrivateKeySource? key)
    {
        List<AuthenticationMethod> methods = [new InteractiveStep(this), new PasswordStep(this)];
        if (key is not null)
        {
            methods.Insert(0, new KeyStep(this, key));
        }

        return [.. methods];
    }

    /// <summary>Withdraws a question that is still open.</summary>
    internal void End() => _over.Cancel();

    private void Begin(string method, Session session)
    {
        cancellationToken.ThrowIfCancellationRequested();
        if (Session is null)
        {
            Session = session;
            session.Disconnected += (_, _) => End();
        }

        Started?.Invoke(method);
    }

    /// <summary>
    /// The vault's password answers the first prompt for a password, once for all methods: a second try would only count
    /// towards a lockout. The same prompt again means the answer was wrong.
    /// Blocks: SSH.NET authenticates synchronously, on a thread of our own.
    /// </summary>
    private string Answer(AuthPrompt prompt, string text, bool isPassword)
    {
        var isRetry = !_seen.Add(text) || (isPassword && _storedPasswordUsed);
        if (!isRetry && isPassword && request.Password is { } stored)
        {
            _storedPasswordUsed = true;
            return stored;
        }

        try
        {
            return request.Prompts.RespondAsync(prompt with { IsRetry = isRetry }, _over.Token).GetAwaiter().GetResult()
                ?? throw new SshFailureException(new SshFailure.Cancelled());
        }
        catch (OperationCanceledException exception) when (_over.IsCancellationRequested && !cancellationToken.IsCancellationRequested)
        {
            throw new SshConnectionException("The server closed the connection", exception);
        }
    }

    /// <summary>One authentication method, run through the SSH.NET one <see cref="Attempt"/> creates.</summary>
    private abstract class Step(Authentication owner) : AuthenticationMethod(owner.Request.Username)
    {
        protected Authentication Owner => owner;

        protected virtual int Attempts => MaxAttempts;

        public sealed override AuthenticationResult Authenticate(Session session)
        {
            owner.Begin(Name, session);
            var result = AuthenticationResult.Failure;
            for (var attempt = 0; attempt < Attempts && result == AuthenticationResult.Failure; attempt++)
            {
                var method = CreateMethod();
                try
                {
                    result = Run(method, session);
                    AllowedAuthentications = method.AllowedAuthentications ?? [];
                    owner.ServerMethods = AllowedAuthentications;
                }
                finally
                {
                    Release(method);
                }
            }

            return result;
        }

        protected virtual AuthenticationResult Run(AuthenticationMethod method, Session session) => method.Authenticate(session);

        protected abstract AuthenticationMethod CreateMethod();

        protected virtual void Release(AuthenticationMethod method) => (method as IDisposable)?.Dispose();
    }

    private sealed class KeyStep(Authentication owner, IPrivateKeySource key) : Step(owner)
    {
        public override string Name => "publickey";

        protected override int Attempts => 1;

        protected override AuthenticationMethod CreateMethod() => new PrivateKeyAuthenticationMethod(Username, key);
    }

    private sealed class PasswordStep(Authentication owner) : Step(owner)
    {
        public override string Name => "password";

        protected override AuthenticationMethod CreateMethod() => new PasswordAuthenticationMethod(
            Username, Owner.Answer(new AuthPrompt.Password(Username, Owner.Request.Host), Name, isPassword: true));
    }

    private sealed class InteractiveStep(Authentication owner) : Step(owner)
    {
        public override string Name => "keyboard-interactive";

        protected override AuthenticationResult Run(AuthenticationMethod method, Session session)
        {
            // Here SSH.NET waits for the user's answer inside its own timeout.
            var timeout = session.ConnectionInfo.Timeout;
            session.ConnectionInfo.Timeout = InteractiveTimeout;
            try
            {
                return method.Authenticate(session);
            }
            finally
            {
                session.ConnectionInfo.Timeout = timeout;
            }
        }

        /// <summary>
        /// Left to the garbage collector. A question may still be open on a thread of SSH.NET, which signals this object when
        /// the question ends; disposed, that is an unhandled exception there and the end of the app.
        /// </summary>
        protected override void Release(AuthenticationMethod method)
        {
        }

        protected override AuthenticationMethod CreateMethod()
        {
            var method = new KeyboardInteractiveAuthenticationMethod(Username);
            method.AuthenticationPrompt += (_, round) =>
            {
                foreach (var field in round.Prompts.OrderBy(field => field.Id))
                {
                    var label = LogText.Clean(field.Request).Trim();
                    var prompt = new AuthPrompt.KeyboardInteractive(
                        Username, Owner.Request.Host, label, LogText.Clean(round.Instruction).Trim(), field.IsEchoed);
                    field.Response = Owner.Answer(
                        prompt, "interactive:" + label, label.StartsWith("password", StringComparison.OrdinalIgnoreCase));
                }
            };
            return method;
        }
    }

    private ConnectionRequest Request => request;
}
