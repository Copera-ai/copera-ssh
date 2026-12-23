using System.ComponentModel;
using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
using Windows.System;

namespace CoperaSSH.App.Details;

/// <summary>New key: paste, import or generate.</summary>
public sealed partial class NewKeyView : UserControl
{
    internal NewKeyView(NewKeyModel model)
    {
        Model = model;
        InitializeComponent();
        TypeBox.ItemsSource = NewKeyModel.KeyTypes;
        model.PropertyChanged += OnModelChanged;
        Unloaded += (_, _) =>
        {
            model.PropertyChanged -= OnModelChanged;
            Bindings.StopTracking();
        };
        ShowMode();
    }

    public NewKeyModel Model { get; }

    private void OnModelChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (change.PropertyName is null or "" or nameof(NewKeyModel.FileName) or nameof(NewKeyModel.KeyType))
        {
            ShowMode();
        }
    }

    private void ShowMode()
    {
        Modes.SelectedItem = Model.Mode switch
        {
            NewKeyMode.Import => ImportItem,
            NewKeyMode.Generate => GenerateItem,
            _ => PasteItem,
        };
        KeyBox.Visibility = KeyLabel.Visibility = Show.If(Model.Mode == NewKeyMode.Paste);
        DropArea.Visibility = Show.If(Model.Mode == NewKeyMode.Import);
        TypeBox.Visibility = TypeHint.Visibility = Show.If(Model.Mode == NewKeyMode.Generate);
        FileText.Text = Model.FileName ?? "Drop a private key file here";
        TypeBox.SelectedItem = Model.KeyType;
        TypeHint.Text = Model.KeyType.Hint;
    }

    private void OnModeChosen(SelectorBar sender, SelectorBarSelectionChangedEventArgs args) =>
        Model.Mode = sender.SelectedItem == ImportItem ? NewKeyMode.Import
            : sender.SelectedItem == GenerateItem ? NewKeyMode.Generate
            : NewKeyMode.Paste;

    private void OnTypeChosen(object sender, SelectionChangedEventArgs e)
    {
        if (TypeBox.SelectedItem is KeyTypeChoice type)
        {
            Model.KeyType = type;
        }
    }

    private void OnChooseFile(object sender, RoutedEventArgs e) => Guarded.Run(Model.ChooseFileAsync);

    private void OnDragOver(object sender, DragEventArgs e)
    {
        if (e.DataView.Contains(StandardDataFormats.StorageItems))
        {
            e.AcceptedOperation = DataPackageOperation.Copy;
            e.DragUIOverride.Caption = "Import this key";
        }
    }

    private void OnDrop(object sender, DragEventArgs e) => Guarded.Run(async () =>
    {
        if ((await e.DataView.GetStorageItemsAsync()).OfType<StorageFile>().FirstOrDefault() is { } file)
        {
            await Model.LoadFileAsync(file.Path);
        }
    });

    private void OnPassphraseKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            e.Handled = true;
            Guarded.Run(Model.SaveAsync);
        }
    }

    private void OnCancel(object sender, RoutedEventArgs e) => Model.CancelSaving();

    private void OnSave(object sender, RoutedEventArgs e) => Guarded.Run(Model.SaveAsync);
}
