using System.Text.Json.Serialization;
using CoperaSSH.Core;

namespace CoperaSSH.Terminal;

/// <summary>A message from the page. Which fields are set depends on the type.</summary>
internal sealed record PageMessage
{
    [JsonPropertyName("t")]
    public string Type { get; init; } = "";

    [JsonPropertyName("d")]
    public string? Data { get; init; }

    [JsonPropertyName("n")]
    public int Count { get; init; }

    [JsonPropertyName("cols")]
    public int Columns { get; init; }

    public int Rows { get; init; }

    public double X { get; init; }

    public double Y { get; init; }

    public bool Selection { get; init; }
}

/// <summary>A command to the page. Output carries its size, which the page sends back once it is drawn.</summary>
internal sealed record HostCommand(
    [property: JsonPropertyName("t")] string Type,
    [property: JsonPropertyName("d")] string? Data = null,
    [property: JsonPropertyName("n")] int? Count = null);

internal sealed record HostOptions(
    [property: JsonPropertyName("t")] string Type, string FontName, double FontSize, string CursorStyle, bool CursorBlink,
    int Scrollback, bool FlashOnBell, IReadOnlyDictionary<string, string> Theme, IReadOnlyList<string> Shortcuts)
{
    private static readonly string[] AnsiNames = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"];

    internal static HostOptions From(TerminalAppearance appearance, IReadOnlyList<string> shortcuts) => new(
        "options", appearance.FontName, appearance.FontSize,
        appearance.CursorStyle switch
        {
            TerminalCursorStyle.Underline => "underline",
            TerminalCursorStyle.Bar => "bar",
            _ => "block",
        },
        appearance.CursorBlinks, appearance.ScrollbackLines, appearance.Bell == TerminalBell.Visual, Colors(appearance.Theme), shortcuts);

    /// <summary>The names of xterm.js' ITheme.</summary>
    private static Dictionary<string, string> Colors(TerminalTheme theme)
    {
        var colors = new Dictionary<string, string>
        {
            ["background"] = theme.Background.ToString(),
            ["foreground"] = theme.Foreground.ToString(),
            ["cursor"] = theme.Cursor.ToString(),
            ["cursorAccent"] = theme.Background.ToString(),
            ["selectionBackground"] = theme.Selection.ToString(),
        };
        for (var index = 0; index < AnsiNames.Length; index++)
        {
            var name = AnsiNames[index];
            colors[name] = theme.Ansi[index].ToString();
            colors[$"bright{char.ToUpperInvariant(name[0])}{name[1..]}"] = theme.Ansi[index + AnsiNames.Length].ToString();
        }

        return colors;
    }
}

[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull)]
[JsonSerializable(typeof(PageMessage))]
[JsonSerializable(typeof(HostCommand))]
[JsonSerializable(typeof(HostOptions))]
internal sealed partial class MessageJson : JsonSerializerContext;
