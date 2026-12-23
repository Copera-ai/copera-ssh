using System.ComponentModel;
using System.Diagnostics;
using CoperaSSH.Desktop;
using Microsoft.UI.Windowing;
using Microsoft.Windows.Storage.Pickers;
using Windows.ApplicationModel.DataTransfer;

namespace CoperaSSH.App.Shell;

/// <summary>Clipboard and file pickers.</summary>
internal sealed class DesktopShell(AppWindow window) : IShell
{
    public void CopyText(string text)
    {
        var package = new DataPackage();
        package.SetText(text);
        Clipboard.SetContent(package);
    }

    public void CopySecret(string text)
    {
        var package = new DataPackage();
        package.SetText(text);
        Clipboard.SetContentWithOptions(package, new ClipboardContentOptions { IsAllowedInHistory = false, IsRoamable = false });
    }

    public void ToggleFullScreen() => window.SetPresenter(
        window.Presenter.Kind == AppWindowPresenterKind.FullScreen ? AppWindowPresenterKind.Default : AppWindowPresenterKind.FullScreen);

    public bool OpenFile(string path)
    {
        try
        {
            using var process = Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
            return true;
        }
        catch (Exception exception) when (exception is Win32Exception or FileNotFoundException)
        {
            return false;
        }
    }

    public async Task<string?> PickFileAsync(string action)
    {
        var picker = new FileOpenPicker(window.Id) { CommitButtonText = action, SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
        picker.FileTypeFilter.Add("*");
        return (await picker.PickSingleFileAsync())?.Path;
    }

    public async Task<string?> PickSaveFileAsync(string suggestedName, string kind, string extension)
    {
        var picker = new FileSavePicker(window.Id) { SuggestedFileName = suggestedName };
        picker.FileTypeChoices.Add(kind, [extension]);
        return (await picker.PickSaveFileAsync())?.Path;
    }
}
