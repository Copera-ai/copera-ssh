using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.Terminal;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace CoperaSSH.App.Settings;

/// <summary>The settings page. Every choice counts at once, also in the terminals that are open.</summary>
public sealed partial class SettingsView : UserControl
{
    private MainModel? _model;
    private bool _isShowing;

    public SettingsView() => InitializeComponent();

    private TerminalSettings Terminal => _model!.Services.Settings.Current.Terminal;

    internal void Attach(MainModel model)
    {
        _model = model;
        _isShowing = true;
        ThemeChoice.SelectedIndex = (int)model.Services.Settings.Current.Theme;
        ShowTerminal();
        _isShowing = false;
        TerminalThemeChoice.Chosen += (_, theme) => Change(terminal => terminal with { ThemeId = theme.Id });
        Account.Attach(model.Account);
        Updates.Attach(model.Updates);
        VersionText.Text = $"{AppBrand.Name} {App.Version}";
    }

    internal void OnShown() => Account.LoadDevices();

    private void OnLicencesClicked(object sender, RoutedEventArgs e) =>
        _model?.Services.Shell.OpenFile(Path.Combine(AppContext.BaseDirectory, "licenses", "THIRD-PARTY-NOTICES.txt"));

    private void ShowTerminal()
    {
        var fonts = Native.FixedWidthFonts();
        FontChoice.ItemsSource = fonts.Contains(Terminal.FontName) ? fonts : [Terminal.FontName, .. fonts];
        FontChoice.SelectedItem = Terminal.FontName;
        FontSizeBox.Value = Terminal.FontSize;
        TerminalThemeChoice.Theme = TerminalTheme.Named(Terminal.ThemeId);
        CursorChoice.SelectedIndex = (int)Terminal.CursorStyle;
        BlinkSwitch.IsOn = Terminal.CursorBlinks;
        BellChoice.SelectedIndex = (int)Terminal.Bell;
        ScrollbackBox.Value = Terminal.ScrollbackLines;
        KeepaliveBox.Value = Terminal.KeepaliveSeconds;
        ShowSample();
    }

    private void ShowSample() => (FontSample.FontFamily, FontSample.FontSize) = (new FontFamily(Terminal.FontName), Terminal.FontSize);

    private void Change(Func<TerminalSettings, TerminalSettings> change)
    {
        if (!_isShowing && _model is { } model)
        {
            model.Services.Settings.Update(settings => settings with { Terminal = change(settings.Terminal) });
            ShowSample();
        }
    }

    private void OnThemeChosen(object sender, SelectionChangedEventArgs e) =>
        _model?.Services.Settings.Update(settings => settings with { Theme = (AppTheme)ThemeChoice.SelectedIndex });

    private void OnFontChosen(object sender, SelectionChangedEventArgs e)
    {
        if (FontChoice.SelectedItem is string name)
        {
            Change(terminal => terminal with { FontName = name });
        }
    }

    private void OnCursorChosen(object sender, SelectionChangedEventArgs e) =>
        Change(terminal => terminal with { CursorStyle = (TerminalCursorStyle)CursorChoice.SelectedIndex });

    private void OnBlinkToggled(object sender, RoutedEventArgs e) => Change(terminal => terminal with { CursorBlinks = BlinkSwitch.IsOn });

    private void OnBellChosen(object sender, SelectionChangedEventArgs e) =>
        Change(terminal => terminal with { Bell = (TerminalBell)BellChoice.SelectedIndex });

    /// <summary>An emptied field goes back to what it was.</summary>
    private void OnNumberChanged(NumberBox sender, NumberBoxValueChangedEventArgs args)
    {
        if (_isShowing || _model is null)
        {
            return;
        }

        if (double.IsNaN(args.NewValue))
        {
            sender.Value = args.OldValue;
            return;
        }

        var value = (int)args.NewValue;
        Change(terminal => sender == FontSizeBox ? terminal with { FontSize = value }
            : sender == ScrollbackBox ? terminal with { ScrollbackLines = value }
            : terminal with { KeepaliveSeconds = value });
    }
}
