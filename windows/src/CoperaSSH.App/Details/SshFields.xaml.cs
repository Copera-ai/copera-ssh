using System.ComponentModel;
using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Details;

/// <summary>Port, username, password and key of a host, or the ones a group hands down.</summary>
public sealed partial class SshFields : UserControl
{
    private IReadOnlyList<KeyChoice> _keys = [];
    private bool _isShowing;

    public SshFields() => InitializeComponent();

    public ConnectionDetailsModel? Model { get; private set; }

    internal void Attach(ConnectionDetailsModel model)
    {
        Model = model;
        Explanation.Visibility = Show.If(model is GroupDetailsModel);
        Bindings.Update();
        model.PropertyChanged += OnModelChanged;
        Unloaded += (_, _) =>
        {
            model.PropertyChanged -= OnModelChanged;
            Bindings.StopTracking();
        };
        ShowKey();
    }

    private void OnModelChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (string.IsNullOrEmpty(change.PropertyName))
        {
            ShowKey();
        }
    }

    private void ShowKey()
    {
        _isShowing = true;
        var keys = Model!.Keys;
        if (!keys.SequenceEqual(_keys))
        {
            KeyBox.ItemsSource = _keys = keys;
        }

        KeyBox.SelectedIndex = Math.Max(0, _keys.TakeWhile(key => key.Id != Model.KeyId).Count() % _keys.Count);
        IsEnabled = Model.IsSaved;
        _isShowing = false;
    }

    private void OnKeyChosen(object sender, SelectionChangedEventArgs e)
    {
        if (!_isShowing && KeyBox.SelectedItem is KeyChoice key)
        {
            Model!.KeyId = key.Id;
        }
    }

    private void OnNewKey(object sender, RoutedEventArgs e) => Model!.Main.StartNewKeyFor(Model);
}
