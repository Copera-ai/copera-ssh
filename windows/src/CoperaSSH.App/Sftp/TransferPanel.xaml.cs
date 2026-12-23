using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using CoperaSSH.Sftp;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Sftp;

/// <summary>The transfers of both panes. Collapses to its header, and is gone while there are none.</summary>
public sealed partial class TransferPanel : UserControl
{
    private readonly TransferList _transfers;

    internal TransferPanel(TransferList transfers)
    {
        _transfers = transfers;
        InitializeComponent();
        List.ItemsSource = transfers.Rows;
        List.ContainerContentChanging += (_, e) =>
        {
            if (e.Item is TransferRow row)
            {
                AutomationProperties.SetName(e.ItemContainer, $"{row.Name} {row.Destination}");
            }
        };
        transfers.PropertyChanged += (_, _) => Refresh();
        transfers.Rows.CollectionChanged += (_, _) => Refresh();
        Refresh();
    }

    public static string DirectionOf(TransferProgress progress) => progress?.Request.Direction switch
    {
        TransferDirection.Upload => Glyphs.Upload,
        TransferDirection.Download => Glyphs.Download,
        _ => Glyphs.Copy,
    };

    public static string ResultOf(TransferProgress progress) => progress?.State switch
    {
        TransferState.Completed => Glyphs.Check,
        TransferState.Failed => Glyphs.Warning,
        TransferState.Cancelled or TransferState.Skipped => "\uE738",
        _ => "",
    };

    public static Visibility IfActive(bool isFinished) => Show.IfNot(isFinished);

    private void Refresh()
    {
        Visibility = Show.If(_transfers.Rows.Count > 0);
        List.Visibility = Show.IfNot(_transfers.IsCollapsed);
        Chevron.Glyph = _transfers.IsCollapsed ? Glyphs.ChevronUp : Glyphs.ChevronDown;
        SummaryText.Text = _transfers.Summary;
        AutomationProperties.SetName(Header, $"Transfers, {_transfers.Summary}, {(_transfers.IsCollapsed ? "collapsed" : "expanded")}");
        ClearButton.Visibility = Show.If(_transfers.HasFinished);
        CancelButton.Visibility = Show.If(_transfers.ActiveCount > 0);
    }

    private void OnToggle(object sender, RoutedEventArgs e) => _transfers.IsCollapsed = !_transfers.IsCollapsed;

    private void OnClear(object sender, RoutedEventArgs e) => _transfers.ClearFinished();

    private void OnCancelAll(object sender, RoutedEventArgs e) => _transfers.CancelAll();

    private void OnCancel(object sender, RoutedEventArgs e)
    {
        if (VisualTree.FindAbove<ListViewItem>(sender, List)?.Content is TransferRow row)
        {
            _transfers.Cancel(row);
        }
    }
}
