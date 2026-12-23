using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace CoperaSSH.App.Controls;

/// <summary>Lays its children out in lines, as words of a text.</summary>
public sealed partial class WrapPanel : Panel
{
    private const double Gap = 6;

    protected override Size MeasureOverride(Size availableSize)
    {
        foreach (var child in Children)
        {
            child.Measure(availableSize);
        }

        return Arrange(availableSize.Width, place: false);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        Arrange(finalSize.Width, place: true);
        return finalSize;
    }

    private Size Arrange(double width, bool place)
    {
        double x = 0, y = 0, line = 0, widest = 0;
        foreach (var child in Children)
        {
            var size = child.DesiredSize;
            if (x > 0 && x + size.Width > width)
            {
                (x, y, line) = (0, y + line + Gap, 0);
            }

            if (place)
            {
                child.Arrange(new Rect(x, y, Math.Min(size.Width, width), size.Height));
            }

            widest = Math.Max(widest, x + size.Width);
            x += size.Width + Gap;
            line = Math.Max(line, size.Height);
        }

        return new Size(widest, y + line);
    }
}
