using CoperaSSH.Core;
using CoperaSSH.Ssh;

namespace CoperaSSH.Desktop;

/// <summary>
/// Brings the questions of a connection, asked on background threads, to the screen: one at a time is
/// <see cref="Pending"/>. Create and use it on the UI thread.
/// </summary>
public sealed class PromptBroker : ObservableObject, IPromptResponder
{
    private readonly SynchronizationContext _context =
        SynchronizationContext.Current ?? throw new InvalidOperationException("Create it on the UI thread.");

    private readonly List<Question> _questions = [];

    /// <summary>The question on screen; compare references to know whether it is still the same.</summary>
    public Question? Pending
    {
        get;
        private set => SetProperty(ref field, value);
    }

    /// <summary>Answers the question on screen. <c>null</c> cancels the connection.</summary>
    public void Answer(string? text) => (Pending as SecretQuestion)?.Result.TrySetResult(text);

    public void Decide(HostKeyDecision decision) => (Pending as HostKeyQuestion)?.Result.TrySetResult(decision);

    /// <summary>The user gave up: every open question is answered with no.</summary>
    public void CancelAll()
    {
        foreach (var question in _questions.ToList())
        {
            question.Cancel();
        }
    }

    Task<string?> IPromptResponder.RespondAsync(AuthPrompt prompt, CancellationToken cancellationToken) =>
        AskAsync(new SecretQuestion(prompt), question => question.Result.Task, cancellationToken);

    Task<HostKeyDecision> IPromptResponder.ConfirmHostKeyAsync(UnknownHostKey key, CancellationToken cancellationToken) =>
        AskAsync(new HostKeyQuestion(key), question => question.Result.Task, cancellationToken);

    private async Task<T> AskAsync<TQuestion, T>(TQuestion question, Func<TQuestion, Task<T>> answer, CancellationToken cancellationToken)
        where TQuestion : Question
    {
        _context.Post(_ => Show(question), null);
        try
        {
            return await answer(question).WaitAsync(cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            _context.Post(_ => Remove(question), null);
        }
    }

    private void Show(Question question)
    {
        _questions.Add(question);
        Pending = _questions[0];
    }

    private void Remove(Question question)
    {
        _questions.Remove(question);
        Pending = _questions.FirstOrDefault();
    }

    public abstract class Question
    {
        private protected Question()
        {
        }

        internal abstract void Cancel();
    }

    public sealed class SecretQuestion : Question
    {
        internal SecretQuestion(AuthPrompt prompt) => Prompt = prompt;

        public AuthPrompt Prompt { get; }

        internal TaskCompletionSource<string?> Result { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        internal override void Cancel() => Result.TrySetResult(null);
    }

    public sealed class HostKeyQuestion : Question
    {
        internal HostKeyQuestion(UnknownHostKey key) => Key = key;

        public UnknownHostKey Key { get; }

        internal TaskCompletionSource<HostKeyDecision> Result { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        internal override void Cancel() => Result.TrySetResult(HostKeyDecision.Reject);
    }
}
