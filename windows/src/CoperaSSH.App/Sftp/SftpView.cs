using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Sftp;

/// <summary>The SFTP tab: two panes side by side and the transfers below them.</summary>
internal sealed partial class SftpView : UserControl
{
    private readonly PaneView _left;
    private readonly PaneView _right;
    private PaneView _last;

    public SftpView(MainModel main)
    {
        (_left, _right) = (new PaneView(main, main.Sftp.Left), new PaneView(main, main.Sftp.Right));
        _last = _left;
        _left.GotFocus += (_, _) => _last = _left;
        _right.GotFocus += (_, _) => _last = _right;
        var divider = new Border { Style = (Style)Application.Current.Resources["DividerStyle"] };
        var transfers = new TransferPanel(main.Sftp.Transfers);
        Grid.SetColumn(divider, 1);
        Grid.SetColumn(_right, 2);
        Grid.SetRow(transfers, 1);
        Grid.SetColumnSpan(transfers, 3);
        Content = new Grid
        {
            ColumnDefinitions =
            {
                new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) },
                new ColumnDefinition { Width = GridLength.Auto },
                new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) },
            },
            RowDefinitions = { new RowDefinition { Height = new GridLength(1, GridUnitType.Star) }, new RowDefinition { Height = GridLength.Auto } },
            Children = { _left, divider, _right, transfers },
        };
        Loaded += (_, _) => Guarded.Run(main.Sftp.StartAsync);
    }

    /// <summary>To the pane used last.</summary>
    public void TakeFocus() => _last.TakeFocus();
}
