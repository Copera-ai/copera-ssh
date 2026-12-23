using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace CoperaSSH.App.Controls;

/// <summary>
/// The brushes of Styles.xaml for code that cannot use a style. <c>Application.Current.Resources[key]</c> answers for the theme
/// of Windows, which is not always the theme of the window. Ask again when the theme changes.
/// </summary>
internal static class ThemeBrush
{
    /// <returns><c>null</c> in high contrast, where the default colour is the right one.</returns>
    public static Brush? For(FrameworkElement element, string key)
    {
        var theme = element.ActualTheme == ElementTheme.Light ? "Light" : "Dark";
        return new Windows.UI.ViewManagement.AccessibilitySettings().HighContrast ? null
            : Application.Current.Resources.MergedDictionaries
                .Where(dictionary => dictionary.ThemeDictionaries.ContainsKey(theme))
                .Select(dictionary => (ResourceDictionary)dictionary.ThemeDictionaries[theme])
                .Where(dictionary => dictionary.ContainsKey(key))
                .Select(dictionary => (Brush)dictionary[key])
                .FirstOrDefault();
    }
}
