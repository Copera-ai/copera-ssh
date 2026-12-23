using CoperaSSH.App.Vaults;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.App.Account;
using CoperaSSH.Sftp;
using CoperaSSH.Sync;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Shell;

/// <summary>Shows the models' questions as content dialogs. Only one can be open: the next one waits.</summary>
internal sealed class DialogHost(FrameworkElement root) : IDialogs
{
    private Task _last = Task.CompletedTask;

    /// <summary>The last question is gone. Windows gives the keyboard back to a control, but not to a web view.</summary>
    public event EventHandler? AllClosed;

    public async Task<DialogChoice> AskAsync(ConfirmRequest request)
    {
        var content = new StackPanel { Spacing = 16 };
        content.Children.Add(new TextBlock { Text = request.Message, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        if (request.Item is { } card)
        {
            content.Children.Add(new ItemCard { Card = card, IsReadOnly = true });
        }

        var dialog = new ContentDialog
        {
            Title = request.Title,
            Content = new ScrollViewer { Content = content },
            PrimaryButtonText = request.Action,
            SecondaryButtonText = request.SecondaryAction ?? "",
            CloseButtonText = request.HasCancel ? "Cancel" : "",
            DefaultButton = request.IsDestructive ? ContentDialogButton.Close : ContentDialogButton.Primary,
        };
        return await ShowAsync(dialog) switch
        {
            ContentDialogResult.Primary => DialogChoice.Primary,
            ContentDialogResult.Secondary => DialogChoice.Secondary,
            _ => DialogChoice.Cancel,
        };
    }

    public async Task<string?> AskTextAsync(string title, string label, string text, string action)
    {
        var field = new TextBox { Header = label, Text = text, MinWidth = 360 };
        field.SelectAll();
        var dialog = new ContentDialog
        {
            Title = title,
            Content = field,
            PrimaryButtonText = action,
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            IsPrimaryButtonEnabled = text.NonBlank() is not null,
        };
        field.TextChanged += (_, _) => dialog.IsPrimaryButtonEnabled = field.Text.NonBlank() is not null;
        return await ShowAsync(dialog) == ContentDialogResult.Primary ? field.Text : null;
    }

    public async Task<PermissionMode?> AskPermissionsAsync(string name, PermissionMode mode)
    {
        var editor = new PermissionEditor(mode);
        var dialog = new ContentDialog
        {
            Title = $"Permissions of “{name}”",
            Content = editor,
            PrimaryButtonText = "Apply",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            IsPrimaryButtonEnabled = false,
        };
        editor.Changed += (_, _) => dialog.IsPrimaryButtonEnabled = editor.Mode is { } typed && typed != mode;
        return await ShowAsync(dialog) == ContentDialogResult.Primary ? editor.Mode : null;
    }

    public async Task<ConflictDecision> AskConflictAsync(ConflictQuestion question, CancellationToken cancellationToken)
    {
        var editor = new ConflictChoice(question);
        var dialog = new ContentDialog
        {
            Title = question.Title,
            Content = editor,
            PrimaryButtonText = "Continue",
            CloseButtonText = "Stop",
            DefaultButton = ContentDialogButton.Primary,
        };
        var result = await ShowAsync(dialog, cancellationToken);
        cancellationToken.ThrowIfCancellationRequested();
        return result == ContentDialogResult.Primary ? editor.Decision : new ConflictDecision(ConflictResolution.Cancel);
    }

    public async Task ShowRecoveryKeyAsync(AccountModel account, RecoveryKeyChange change)
    {
        var content = new StackPanel { Spacing = 16, Width = 440 };
        content.Children.Add(new TextBlock
        {
            Text = change.IsConfirmed
                ? "Store it somewhere safe and offline. The previous key no longer works, and this one is shown only once."
                : RecoveryKeyChange.UnconfirmedMessage,
            TextWrapping = TextWrapping.Wrap,
        });
        content.Children.Add(new RecoveryKeyGrid(change.RecoveryKey));
        content.Children.Add(RecoveryKeyGrid.Actions(account, change.RecoveryKey));
        var saved = new CheckBox { Content = "I saved it somewhere safe" };
        content.Children.Add(saved);
        var dialog = new ContentDialog
        {
            Title = "Your new recovery key", Content = new ScrollViewer { Content = content }, PrimaryButtonText = "Done",
            IsPrimaryButtonEnabled = false,
        };
        saved.Click += (_, _) => dialog.IsPrimaryButtonEnabled = saved.IsChecked == true;
        dialog.Closing += (_, e) => e.Cancel = saved.IsChecked != true; // Escape would lose a key that is shown once.
        await ShowAsync(dialog);
    }

    /// <summary>Shows a dialog the window built itself, in its turn. Cancelling closes it.</summary>
    public async Task<ContentDialogResult> ShowAsync(ContentDialog dialog, CancellationToken cancellationToken = default)
    {
        var before = _last;
        var turn = new TaskCompletionSource();
        _last = turn.Task;
        await before;
        try
        {
            cancellationToken.ThrowIfCancellationRequested();
            dialog.XamlRoot = root.XamlRoot;
            dialog.RequestedTheme = root.ActualTheme;
            dialog.Style = (Style)Application.Current.Resources["DefaultContentDialogStyle"];
            using var cancelled = cancellationToken.Register(() => root.DispatcherQueue.TryEnqueue(dialog.Hide));
            return await dialog.ShowAsync();
        }
        finally
        {
            turn.SetResult();
            if (_last == turn.Task)
            {
                AllClosed?.Invoke(this, EventArgs.Empty);
            }
        }
    }
}
