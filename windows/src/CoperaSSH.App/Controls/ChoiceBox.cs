using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace CoperaSSH.App.Controls;

/// <summary>
/// A drop-down that the mouse wheel changes only while its list is open. The plain one also changes when it is closed and has
/// the focus, so scrolling the page over a box used before would change a setting unseen.
/// </summary>
public sealed partial class ChoiceBox : ComboBox
{
    protected override void OnPointerWheelChanged(PointerRoutedEventArgs e)
    {
        if (IsDropDownOpen)
        {
            base.OnPointerWheelChanged(e);
        }
    }
}
