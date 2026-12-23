using CoperaSSH.App.Account;
using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Settings;

/// <summary>Settings › Updates.</summary>
public sealed partial class UpdatesCard : UserControl
{
    private readonly TextBlock _summary = GateParts.Text("", "SecondaryTextStyle");
    private readonly TextBlock _error = GateParts.Text("", "ErrorTextStyle");
    private readonly ProgressBar _progress = new();
    private readonly ToggleSwitch _automatic = new() { Header = "Check for updates automatically" };
    private readonly Button _check;
    private readonly Button _restart;
    private UpdatesModel? _updates;

    public UpdatesCard()
    {
        var title = GateParts.Text("Updates", "BodyStrongTextBlockStyle");
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
        AutomationProperties.SetLiveSetting(_summary, AutomationLiveSetting.Polite);
        AutomationProperties.SetName(_progress, "Download");
        _check = GateParts.BarButton("Check now", () => Guarded.Run(_updates!.CheckAsync));
        _restart = GateParts.Button("Restart to update", null, () => Guarded.Run(_updates!.RestartAsync), isPrimary: true);
        _restart.HorizontalAlignment = HorizontalAlignment.Left;
        _automatic.Toggled += (_, _) => _updates!.ChecksAutomatically = _automatic.IsOn;
        Content = new StackPanel
        {
            Style = (Style)Application.Current.Resources["PanelCardStyle"],
            Children = { title, _summary, _error, _progress, _check, _restart, _automatic },
        };
    }

    internal void Attach(UpdatesModel updates)
    {
        _updates = updates;
        _automatic.IsOn = updates.ChecksAutomatically;
        updates.PropertyChanged += (_, _) => Draw();
        Draw();
    }

    private void Draw()
    {
        var updates = _updates!;
        (_summary.Text, _error.Text) = (updates.Summary, updates.Error ?? "");
        (_summary.Visibility, _error.Visibility) = (Show.IfText(updates.Summary), Show.IfText(updates.Error));
        _progress.Visibility = Show.If(updates.Progress is not null);
        _progress.Value = updates.Progress ?? 0;
        _check.Visibility = Show.If(updates.IsAvailable && !updates.CanRestart);
        _check.IsEnabled = updates.CanCheck;
        _restart.Visibility = Show.If(updates.CanRestart);
        _automatic.Visibility = Show.If(updates.IsAvailable);
    }
}
