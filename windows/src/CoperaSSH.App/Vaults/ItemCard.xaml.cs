using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace CoperaSSH.App.Vaults;

/// <summary>One card: icon tile, title, a line below, and a pencil while the pointer is over it.</summary>
public sealed partial class ItemCard : UserControl
{
    public static readonly DependencyProperty CardProperty = DependencyProperty.Register(
        nameof(Card), typeof(CardModel), typeof(ItemCard), new PropertyMetadata(null, (card, _) => ((ItemCard)card).Bindings.Update()));

    public ItemCard() => InitializeComponent();

    public event EventHandler? EditRequested;

    public CardModel? Card
    {
        get => (CardModel?)GetValue(CardProperty);
        set => SetValue(CardProperty, value);
    }

    /// <summary>In a dialog the card only says what the question is about.</summary>
    public bool IsReadOnly { get; set; }

    private void OnPointerEntered(object sender, PointerRoutedEventArgs e) =>
        EditButton.Visibility = Controls.Show.If(!IsReadOnly && Card is not null and not { Kind: CardKind.KnownHost });

    private void OnPointerLeft(object sender, PointerRoutedEventArgs e) => EditButton.Visibility = Visibility.Collapsed;

    private void OnEdit(object sender, RoutedEventArgs e) => EditRequested?.Invoke(this, EventArgs.Empty);
}
