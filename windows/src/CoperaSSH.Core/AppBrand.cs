using System.Text.Json;

namespace CoperaSSH.Core;

/// <summary>
/// Display branding, read from <c>brand/brand.json</c>, which the build embeds here. The product name is written nowhere
/// else: UI code always goes through this class.
/// </summary>
public static class AppBrand
{
    private static readonly Dictionary<string, string> Values = Load();

    /// <summary>Product name as users see it.</summary>
    public static string Name => Values["name"];

    /// <summary>Lowercase name for files and folders.</summary>
    public static string Slug => Values["slug"];

    /// <summary>Application identifier. Frozen after release: updates and stored data hang on it.</summary>
    public static string BundleId => Values["bundleId"];

    /// <summary>Scheme of the links that open the app.</summary>
    public static string UrlScheme => Values["urlScheme"];

    /// <summary>GitHub repository, <c>owner/name</c>. Releases and updates come from it.</summary>
    public static string Repository => Values["repo"];

    public static Uri SupportUrl => new(Values["supportUrl"]);

    private static Dictionary<string, string> Load()
    {
        using var stream = typeof(AppBrand).Assembly.GetManifestResourceStream("brand.json")
            ?? throw new InvalidOperationException("brand.json is not embedded");
        return JsonSerializer.Deserialize<Dictionary<string, string>>(stream)
            ?? throw new InvalidOperationException("brand.json is empty");
    }
}
