namespace CoperaSSH.Core;

/// <summary>
/// Bundled themes. Each palette is the public, MIT-licensed definition of the named scheme (Dracula, Nord, Solarized,
/// Gruvbox, Tokyo Night, Catppuccin).
/// </summary>
public sealed partial record TerminalTheme
{
    public const string DefaultId = "dracula";

    private static readonly string[] SolarizedAnsi =
    [
        "#073642", "#DC322F", "#859900", "#B58900", "#268BD2", "#D33682", "#2AA198", "#EEE8D5",
        "#002B36", "#CB4B16", "#586E75", "#657B83", "#839496", "#6C71C4", "#93A1A1", "#FDF6E3",
    ];

    public static TerminalTheme Dracula { get; } = new(
        "dracula", "Dracula", background: "#282A36", foreground: "#F8F8F2", cursor: "#F8F8F2", selection: "#44475A",
        [
            "#21222C", "#FF5555", "#50FA7B", "#F1FA8C", "#BD93F9", "#FF79C6", "#8BE9FD", "#F8F8F2",
            "#6272A4", "#FF6E6E", "#69FF94", "#FFFFA5", "#D6ACFF", "#FF92DF", "#A4FFFF", "#FFFFFF",
        ]);

    public static TerminalTheme Nord { get; } = new(
        "nord", "Nord", background: "#2E3440", foreground: "#D8DEE9", cursor: "#D8DEE9", selection: "#434C5E",
        [
            "#3B4252", "#BF616A", "#A3BE8C", "#EBCB8B", "#81A1C1", "#B48EAD", "#88C0D0", "#E5E9F0",
            "#4C566A", "#BF616A", "#A3BE8C", "#EBCB8B", "#81A1C1", "#B48EAD", "#8FBCBB", "#ECEFF4",
        ]);

    public static TerminalTheme SolarizedDark { get; } = new(
        "solarized-dark", "Solarized Dark", background: "#002B36", foreground: "#839496", cursor: "#93A1A1", selection: "#073642",
        SolarizedAnsi);

    public static TerminalTheme SolarizedLight { get; } = new(
        "solarized-light", "Solarized Light", background: "#FDF6E3", foreground: "#657B83", cursor: "#586E75", selection: "#EEE8D5",
        SolarizedAnsi);

    public static TerminalTheme GruvboxDark { get; } = new(
        "gruvbox-dark", "Gruvbox Dark", background: "#282828", foreground: "#EBDBB2", cursor: "#EBDBB2", selection: "#504945",
        [
            "#282828", "#CC241D", "#98971A", "#D79921", "#458588", "#B16286", "#689D6A", "#A89984",
            "#928374", "#FB4934", "#B8BB26", "#FABD2F", "#83A598", "#D3869B", "#8EC07C", "#EBDBB2",
        ]);

    public static TerminalTheme TokyoNight { get; } = new(
        "tokyo-night", "Tokyo Night", background: "#1A1B26", foreground: "#C0CAF5", cursor: "#C0CAF5", selection: "#283457",
        [
            "#15161E", "#F7768E", "#9ECE6A", "#E0AF68", "#7AA2F7", "#BB9AF7", "#7DCFFF", "#A9B1D6",
            "#414868", "#F7768E", "#9ECE6A", "#E0AF68", "#7AA2F7", "#BB9AF7", "#7DCFFF", "#C0CAF5",
        ]);

    public static TerminalTheme CatppuccinMocha { get; } = new(
        "catppuccin-mocha", "Catppuccin Mocha", background: "#1E1E2E", foreground: "#CDD6F4", cursor: "#F5E0DC", selection: "#585B70",
        [
            "#45475A", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#F5C2E7", "#94E2D5", "#BAC2DE",
            "#585B70", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#F5C2E7", "#94E2D5", "#A6ADC8",
        ]);

    public static IReadOnlyList<TerminalTheme> Catalog { get; } =
        [Dracula, Nord, SolarizedDark, SolarizedLight, GruvboxDark, TokyoNight, CatppuccinMocha];

    /// <summary>Looks a theme up by id; an unknown or missing id falls back to the default.</summary>
    public static TerminalTheme Named(string? id) => Catalog.FirstOrDefault(theme => theme.Id == id) ?? Dracula;
}
