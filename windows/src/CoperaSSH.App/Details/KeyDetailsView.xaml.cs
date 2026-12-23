using System.ComponentModel;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace CoperaSSH.App.Details;

/// <summary>Key details: label, fingerprint, public key and passphrase.</summary>
public sealed partial class KeyDetailsView : UserControl
{
    private bool _wasEditing;

    internal KeyDetailsView(KeyDetailsModel model)
    {
        Model = model;
        InitializeComponent();
        model.PropertyChanged += OnModelChanged;
        Unloaded += (_, _) =>
        {
            model.PropertyChanged -= OnModelChanged;
            Bindings.StopTracking();
        };
        ShowSwitch();
    }

    public KeyDetailsModel Model { get; }

    private void OnModelChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (string.IsNullOrEmpty(change.PropertyName))
        {
            ShowSwitch();
            FollowEditing();
        }
    }

    /// <summary>The fields come and go with the button that was just pressed; the keyboard goes with them.</summary>
    private void FollowEditing()
    {
        if (_wasEditing == Model.IsEditing)
        {
            return;
        }

        _wasEditing = Model.IsEditing;
        Control target = !_wasEditing ? ChangeButton : Model.AsksCurrent ? CurrentBox : NewBox;
        DispatcherQueue.TryEnqueue(() => target.Focus(FocusState.Programmatic)); // Once it is visible.
    }

    private void OnFieldKeyDown(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Enter when Model.CanApply:
                e.Handled = true;
                Guarded.Run(Model.ApplyAsync);
                break;
            case VirtualKey.Escape:
                e.Handled = true;
                Model.Cancel();
                break;
        }
    }

    /// <summary>By hand: turned on, the switch goes back until the passphrase was checked.</summary>
    private void ShowSwitch() => SavedSwitch.IsOn = Model.IsPassphraseSaved;

    private void OnSavedToggled(object sender, RoutedEventArgs e) => Model.IsPassphraseSaved = SavedSwitch.IsOn;

    private void OnChange(object sender, RoutedEventArgs e) => Model.Begin(PassphraseEdit.Change);

    private void OnRemove(object sender, RoutedEventArgs e) => Model.Begin(PassphraseEdit.Remove);

    private void OnCancel(object sender, RoutedEventArgs e) => Model.Cancel();

    private void OnApply(object sender, RoutedEventArgs e) => Guarded.Run(Model.ApplyAsync);

    private void OnExport(object sender, RoutedEventArgs e) => Guarded.Run(Model.ExportPublicKeyAsync);

    private void OnCopy(object sender, RoutedEventArgs e) => Guarded.Run(async () =>
    {
        Model.CopyPublicKey();
        CopyButton.Content = "Copied";
        await Task.Delay(TimeSpan.FromSeconds(1.5));
        CopyButton.Content = "Copy";
    });
}
