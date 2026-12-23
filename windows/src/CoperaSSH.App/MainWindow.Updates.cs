using CoperaSSH.Desktop;
using CoperaSSH.Updates;

namespace CoperaSSH.App;

// Automatic updates. The updater only starts from CloseAsync, when everything is saved and closed.
public sealed partial class MainWindow
{
    private UpdateService CreateUpdates()
    {
        var log = new UpdateLog(_paths.Logs);
        return new UpdateService(
            () => _model.PrepareToUpdateAsync(),
            () => Guarded.Run(CloseAsync),
            UpdateFeed.FromArguments(Environment.GetCommandLineArgs(), log.Write),
            _paths.UpdateFeed,
            log.Write);
    }

    /// <param name="isSaved">False leaves the update for the next exit.</param>
    private void EndUpdates(bool isSaved)
    {
        if (isSaved)
        {
            _updates?.ApplyOnExit();
        }

        _updates?.Dispose();
    }
}
