using CoperaSSH.Sftp;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

public enum DialogChoice
{
    Cancel,
    Primary,
    Secondary,
}

/// <summary>A question with one or two actions. Escape and Cancel are the same answer.</summary>
public sealed record ConfirmRequest(string Title, string Message, string Action)
{
    /// <summary>Removes or overrides something: the dialog's default button is then Cancel.</summary>
    public bool IsDestructive { get; init; }

    public string? SecondaryAction { get; init; }

    /// <summary>The item the question is about, drawn as its card.</summary>
    public CardModel? Item { get; init; }

    /// <summary>False for a notice, which only has its action.</summary>
    public bool HasCancel { get; init; } = true;
}

/// <summary>Modal questions, one at a time. Implemented by the window.</summary>
public interface IDialogs
{
    Task<DialogChoice> AskAsync(ConfirmRequest request);

    /// <summary>One line of text; <c>null</c> when cancelled. The action stays disabled while the text is blank.</summary>
    Task<string?> AskTextAsync(string title, string label, string text, string action);

    /// <summary>The check boxes and the octal field of a file's permissions; <c>null</c> when cancelled.</summary>
    Task<PermissionMode?> AskPermissionsAsync(string name, PermissionMode mode);

    /// <param name="question">What is there already.</param>
    /// <param name="cancellationToken">The transfer was cancelled: the question goes away.</param>
    Task<ConflictDecision> AskConflictAsync(ConflictQuestion question, CancellationToken cancellationToken);

    /// <summary>A new recovery key, shown this once, with ways to keep it.</summary>
    Task ShowRecoveryKeyAsync(AccountModel account, RecoveryKeyChange change);
}

/// <summary>What the models need from Windows.</summary>
public interface IShell
{
    void CopyText(string text);

    /// <summary>Copies something that must not stay in the clipboard history of Windows, nor go to other devices with it.</summary>
    void CopySecret(string text);

    void ToggleFullScreen();

    /// <summary>Opens a file as a double click in Explorer does. False when Windows could not.</summary>
    bool OpenFile(string path);

    /// <summary>A file the user picks; <c>null</c> when cancelled.</summary>
    Task<string?> PickFileAsync(string action);

    /// <summary>Where to save; <c>null</c> when cancelled.</summary>
    Task<string?> PickSaveFileAsync(string suggestedName, string kind, string extension);
}
