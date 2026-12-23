using System.ComponentModel;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Details;

/// <summary>
/// The parent group: type to search, pick one or press Enter to create it. Clearing the text takes the item out of its group.
/// </summary>
public sealed partial class ParentField : UserControl
{
    private readonly AutoSuggestBox _box = new() { Header = "Parent group", PlaceholderText = "None", TextMemberPath = nameof(Suggestion.Name) };
    private ConnectionDetailsModel? _model;
    private bool _wasTyped;

    public ParentField()
    {
        _box.DisplayMemberPath = nameof(Suggestion.Label);
        _box.TextChanged += (_, args) =>
        {
            if (args.Reason == AutoSuggestionBoxTextChangeReason.UserInput)
            {
                _wasTyped = true;
                Suggest();
            }
        };
        _box.GotFocus += (_, _) => Suggest();
        _box.QuerySubmitted += OnSubmitted;
        _box.LostFocus += (_, _) =>
        {
            if (_wasTyped && _box.Text.NonBlank() is null)
            {
                _model!.SetParent(null);
            }

            _wasTyped = false;
            ShowParent();
        };
        Content = _box;
    }

    internal void Attach(ConnectionDetailsModel model)
    {
        _model = model;
        model.PropertyChanged += OnModelChanged;
        Unloaded += (_, _) => model.PropertyChanged -= OnModelChanged;
        ShowParent();
    }

    private void OnModelChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (string.IsNullOrEmpty(change.PropertyName) && !_wasTyped)
        {
            ShowParent();
        }
    }

    private void ShowParent()
    {
        if (_box.Text != _model!.ParentPath)
        {
            _box.Text = _model.ParentPath;
        }

        _box.IsEnabled = _model.IsSaved;
    }

    private void Suggest()
    {
        var typed = _wasTyped ? _box.Text.Trim() : "";
        List<Suggestion> found = [.. _model!.FindGroups(typed).Select(group => new Suggestion(group.Name, group))];
        if (typed.Length > 0 && !found.Exists(suggestion => suggestion.Name.Equals(typed, StringComparison.OrdinalIgnoreCase)))
        {
            found.Add(new Suggestion(typed, null));
        }

        _box.ItemsSource = found;
    }

    private void OnSubmitted(AutoSuggestBox sender, AutoSuggestBoxQuerySubmittedEventArgs args)
    {
        _wasTyped = false;
        if (args.ChosenSuggestion is Suggestion { Group: { } group })
        {
            _model!.SetParent(group.Id);
        }
        else if (args.QueryText.NonBlank() is null)
        {
            _model!.SetParent(null);
        }
        else if (args.QueryText != _model!.ParentPath)
        {
            Guarded.Run(() => _model.SetParentAsync(args.QueryText));
        }
    }

    private sealed record Suggestion(string Name, GroupChoice? Group)
    {
        public string Label => Group is null ? $"Create group “{Name}”" : Group.Path.Length == 0 ? Name : $"{Name}  ({Group.Path})";
    }
}
