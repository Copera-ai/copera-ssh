using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace CoperaSSH.App.Controls;

internal static class VisualTree
{
    /// <summary>The nearest element of a type at or above another; <c>null</c> when it is not below <paramref name="limit"/>.</summary>
    public static T? FindAbove<T>(object? start, UIElement limit)
        where T : DependencyObject
    {
        for (var element = start as DependencyObject; element is not null && element != limit; element = VisualTreeHelper.GetParent(element))
        {
            if (element is T found)
            {
                return found;
            }
        }

        return null;
    }

    /// <summary>The first element of a type below another that fits.</summary>
    public static T? Find<T>(DependencyObject root, Func<T, bool> fits)
        where T : DependencyObject
    {
        for (var index = 0; index < VisualTreeHelper.GetChildrenCount(root); index++)
        {
            var child = VisualTreeHelper.GetChild(root, index);
            if (child is T element && fits(element))
            {
                return element;
            }

            if (Find(child, fits) is { } below)
            {
                return below;
            }
        }

        return null;
    }

    /// <summary>The keyboard is somewhere in an element.</summary>
    public static bool HasFocus(UIElement container)
    {
        for (var element = container.XamlRoot is { } root ? FocusManager.GetFocusedElement(root) as DependencyObject : null;
            element is not null;
            element = VisualTreeHelper.GetParent(element))
        {
            if (element == container)
            {
                return true;
            }
        }

        return false;
    }
}
