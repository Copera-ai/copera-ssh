using CoperaSSH.App.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace CoperaSSH.App.Sessions;

/// <summary>A title, some text, perhaps a field, and a row of buttons: Close at the left, the others at the right.</summary>
internal sealed partial class QuestionPanel : StackPanel
{
    private readonly StackPanel _right = new() { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
    private readonly StackPanel _left = new() { Orientation = Orientation.Horizontal, Spacing = 8 };
    private Control? _first;
    private Button? _default;

    public QuestionPanel(string title, bool isProblem = false)
    {
        Spacing = 12;
        if (title.Length > 0)
        {
            var text = new TextBlock { Text = title, Style = Resource(isProblem ? "ProblemTitleStyle" : "SubtitleTextBlockStyle"), TextWrapping = TextWrapping.Wrap };
            AutomationProperties.SetLiveSetting(text, AutomationLiveSetting.Assertive);
            Children.Add(text);
        }
    }

    /// <summary>The main button waits for a Tab key: an Enter too many must not press it.</summary>
    public bool IsCareful { get; init; }

    /// <summary>False when there is nothing in it to give the keyboard to.</summary>
    public bool TakeFocus() => (_first ?? (IsCareful ? null : _default))?.Focus(FocusState.Programmatic) ?? false;

    public void AddText(string text, string style = "BodyTextBlockStyle")
    {
        if (text.Length > 0)
        {
            Children.Add(new TextBlock { Text = text, Style = Resource(style), TextWrapping = TextWrapping.Wrap });
        }
    }

    /// <summary>A label and a value to compare, such as a fingerprint.</summary>
    public void AddValue(string label, string value)
    {
        var text = new TextBlock { Text = value, Style = Resource("MonospaceTextStyle"), TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetName(text, $"{label}: {value}");
        Children.Add(new StackPanel
        {
            Spacing = 4,
            Children = { new TextBlock { Text = label, Style = Resource("SecondaryTextStyle") }, text },
        });
    }

    /// <summary>Returns how to read the field. Enter presses the main button, which needs some text.</summary>
    public Func<string> AddField(string label, bool isSecret)
    {
        Func<string> read;
        if (isSecret)
        {
            var box = new PasswordBox { Header = label, PasswordRevealMode = PasswordRevealMode.Peek };
            box.PasswordChanged += (_, _) => _default!.IsEnabled = box.Password.Length > 0;
            read = () => box.Password;
            _first = box;
        }
        else
        {
            var box = new TextBox { Header = label, IsSpellCheckEnabled = false };
            box.TextChanged += (_, _) => _default!.IsEnabled = !string.IsNullOrWhiteSpace(box.Text);
            read = () => box.Text;
            _first = box;
        }

        _first.KeyDown += OnFieldKeyDown;
        Children.Add(_first);
        return read;
    }

    public void AddLeft(string text, Action action) => _left.Children.Add(MakeButton(text, action));

    public void AddRight(string text, Action action) => _right.Children.Add(MakeButton(text, action));

    /// <summary>The main button. Add the field before it.</summary>
    public void AddDefault(string text, Action action)
    {
        _default = MakeButton(text, action);
        _default.Style = Resource("AccentButtonStyle");
        _default.IsEnabled = _first is null;
        _right.Children.Add(_default);
    }

    /// <summary>Last of all.</summary>
    public QuestionPanel WithButtons()
    {
        Children.Add(new Grid { Margin = new Thickness(0, 8, 0, 0), Children = { _left, _right } });
        return this;
    }

    private static Button MakeButton(string text, Action action)
    {
        var button = new Button { Content = text };
        button.Click += (_, _) => action();
        return button;
    }

    private static Style Resource(string key) => (Style)Application.Current.Resources[key];

    private void OnFieldKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter && _default is { IsEnabled: true } button)
        {
            e.Handled = true;
            ((Microsoft.UI.Xaml.Automation.Provider.IInvokeProvider)new ButtonAutomationPeer(button)).Invoke();
        }
    }
}
