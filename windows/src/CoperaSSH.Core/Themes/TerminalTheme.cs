using System.Globalization;

namespace CoperaSSH.Core;

/// <summary>An sRGB colour, written <c>#RRGGBB</c>.</summary>
public readonly record struct ThemeColor(byte Red, byte Green, byte Blue)
{
    /// <summary>Relative luminance (0…1), used to tell light themes from dark ones.</summary>
    public double Luminance
    {
        get
        {
            static double Channel(byte value)
            {
                var srgb = value / 255.0;
                return srgb <= 0.03928 ? srgb / 12.92 : Math.Pow((srgb + 0.055) / 1.055, 2.4);
            }

            return (0.2126 * Channel(Red)) + (0.7152 * Channel(Green)) + (0.0722 * Channel(Blue));
        }
    }

    /// <summary>Six hex digits, with or without <c>#</c>; <c>null</c> otherwise.</summary>
    public static ThemeColor? Parse(string hex)
    {
        ArgumentNullException.ThrowIfNull(hex);
        var digits = hex.StartsWith('#') ? hex[1..] : hex;
        // AllowHexSpecifier alone: no sign and no surrounding space may pass as a digit.
        return digits.Length == 6 && uint.TryParse(digits, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out var value)
            ? new ThemeColor((byte)(value >> 16), (byte)(value >> 8), (byte)value)
            : null;
    }

    public override string ToString() => $"#{Red:X2}{Green:X2}{Blue:X2}";
}

/// <summary>
/// A terminal colour scheme: background, foreground, cursor, selection and the 16 ANSI colours (0–7 normal, 8–15 bright).
/// </summary>
public sealed partial record TerminalTheme
{
    private static readonly ThemeColor Black = new(0, 0, 0);
    private static readonly ThemeColor White = new(255, 255, 255);
    private static readonly ThemeColor Gray = new(128, 128, 128);

    /// <summary>A malformed colour falls back: black background, white text, grey ANSI colour.</summary>
    public TerminalTheme(
        string id, string name, string background, string foreground, string cursor, string selection, IReadOnlyList<string> ansi)
    {
        ArgumentNullException.ThrowIfNull(ansi);
        ArgumentOutOfRangeException.ThrowIfNotEqual(ansi.Count, 16);
        Id = id;
        Name = name;
        Background = ThemeColor.Parse(background) ?? Black;
        Foreground = ThemeColor.Parse(foreground) ?? White;
        Cursor = ThemeColor.Parse(cursor) ?? Foreground;
        Selection = ThemeColor.Parse(selection) ?? Foreground;
        Ansi = [.. ansi.Select(color => ThemeColor.Parse(color) ?? Gray)];
    }

    /// <summary>Stable identifier stored in <c>host.terminalTheme</c>; never shown.</summary>
    public string Id { get; }

    public string Name { get; }

    public ThemeColor Background { get; }

    public ThemeColor Foreground { get; }

    public ThemeColor Cursor { get; }

    public ThemeColor Selection { get; }

    public ValueList<ThemeColor> Ansi { get; }

    public bool IsDark => Background.Luminance < 0.4;
}
