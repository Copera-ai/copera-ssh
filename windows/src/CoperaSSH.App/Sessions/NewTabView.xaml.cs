using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace CoperaSSH.App.Sessions;

/// <summary>The page behind "+".</summary>
public sealed partial class NewTabView : UserControl
{
    private readonly NewTabModel _model;

    internal NewTabView(NewTabModel model)
    {
        _model = model;
        InitializeComponent();
        model.PropertyChanged += (_, _) => ShowRows();
        Rows.ContainerContentChanging += (_, e) =>
        {
            if (e.Item is PaletteRow row)
            {
                AutomationProperties.SetName(e.ItemContainer, $"{row.Title}, {row.Subtitle}");
            }
        };
        Loaded += (_, _) => TakeFocus();
        ShowRows();
    }

    public static string GlyphOf(PaletteRowKind kind) => kind switch
    {
        PaletteRowKind.Host => Show.Glyph(CardKind.Host),
        PaletteRowKind.Tab => Glyphs.Terminal,
        _ => Glyphs.Connect,
    };

    internal void TakeFocus()
    {
        if (_model.Query.Length == 0)
        {
            _model.Refresh(); // Sessions opened since then.
        }

        SearchBox.Focus(FocusState.Programmatic);
    }

    private void ShowRows()
    {
        Source.Source = _model.Sections;
        Rows.ItemsSource = Source.View;
        var isEmpty = _model.Sections.Count == 0;
        Empty.Visibility = Show.If(isEmpty);
        (EmptyTitle.Text, EmptyText.Text) = _model.Query.NonBlank() is null
            ? ("Recent sessions", "Sessions you open are listed here. Start typing to find a host.")
            : ("No matches", "");
    }

    private void OnTyped(object sender, TextChangedEventArgs e) => _model.Query = SearchBox.Text;

    private void OnRowClicked(object sender, ItemClickEventArgs e) => ((PaletteRow)e.ClickedItem).Open();

    private void OnSearchKeyDown(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Enter:
                e.Handled = true;
                _model.Submit();
                break;
            case VirtualKey.Down:
                e.Handled = true;
                Rows.Focus(FocusState.Keyboard);
                break;
        }
    }
}
