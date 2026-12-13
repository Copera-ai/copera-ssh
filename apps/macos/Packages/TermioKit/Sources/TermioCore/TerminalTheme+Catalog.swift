import Foundation

/// Bundled themes. Each palette is the public, MIT-licensed definition of the named scheme
/// (Dracula, Nord, Solarized, Gruvbox, Tokyo Night, Catppuccin). Dracula is the default.
extension TerminalTheme {
    public static let defaultID = "dracula"

    public static let catalog: [TerminalTheme] = [
        dracula, nord, solarizedDark, solarizedLight, gruvboxDark, tokyoNight, catppuccinMocha,
    ]

    /// Looks a theme up by id; unknown or nil ids fall back to the default.
    public static func named(_ id: String?) -> TerminalTheme {
        catalog.first { $0.id == id } ?? dracula
    }

    public static let dracula = TerminalTheme(
        id: "dracula", name: "Dracula", background: "#282A36", foreground: "#F8F8F2", cursor: "#F8F8F2",
        selection: "#44475A",
        ansi: [
            "#21222C", "#FF5555", "#50FA7B", "#F1FA8C", "#BD93F9", "#FF79C6", "#8BE9FD", "#F8F8F2",
            "#6272A4", "#FF6E6E", "#69FF94", "#FFFFA5", "#D6ACFF", "#FF92DF", "#A4FFFF", "#FFFFFF",
        ]
    )

    public static let nord = TerminalTheme(
        id: "nord", name: "Nord", background: "#2E3440", foreground: "#D8DEE9", cursor: "#D8DEE9",
        selection: "#434C5E",
        ansi: [
            "#3B4252", "#BF616A", "#A3BE8C", "#EBCB8B", "#81A1C1", "#B48EAD", "#88C0D0", "#E5E9F0",
            "#4C566A", "#BF616A", "#A3BE8C", "#EBCB8B", "#81A1C1", "#B48EAD", "#8FBCBB", "#ECEFF4",
        ]
    )

    public static let solarizedDark = TerminalTheme(
        id: "solarized-dark", name: "Solarized Dark", background: "#002B36", foreground: "#839496",
        cursor: "#93A1A1", selection: "#073642", ansi: solarizedANSI
    )

    public static let solarizedLight = TerminalTheme(
        id: "solarized-light", name: "Solarized Light", background: "#FDF6E3", foreground: "#657B83",
        cursor: "#586E75", selection: "#EEE8D5", ansi: solarizedANSI
    )

    public static let gruvboxDark = TerminalTheme(
        id: "gruvbox-dark", name: "Gruvbox Dark", background: "#282828", foreground: "#EBDBB2", cursor: "#EBDBB2",
        selection: "#504945",
        ansi: [
            "#282828", "#CC241D", "#98971A", "#D79921", "#458588", "#B16286", "#689D6A", "#A89984",
            "#928374", "#FB4934", "#B8BB26", "#FABD2F", "#83A598", "#D3869B", "#8EC07C", "#EBDBB2",
        ]
    )

    public static let tokyoNight = TerminalTheme(
        id: "tokyo-night", name: "Tokyo Night", background: "#1A1B26", foreground: "#C0CAF5", cursor: "#C0CAF5",
        selection: "#283457",
        ansi: [
            "#15161E", "#F7768E", "#9ECE6A", "#E0AF68", "#7AA2F7", "#BB9AF7", "#7DCFFF", "#A9B1D6",
            "#414868", "#F7768E", "#9ECE6A", "#E0AF68", "#7AA2F7", "#BB9AF7", "#7DCFFF", "#C0CAF5",
        ]
    )

    public static let catppuccinMocha = TerminalTheme(
        id: "catppuccin-mocha", name: "Catppuccin Mocha", background: "#1E1E2E", foreground: "#CDD6F4",
        cursor: "#F5E0DC", selection: "#585B70",
        ansi: [
            "#45475A", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#F5C2E7", "#94E2D5", "#BAC2DE",
            "#585B70", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#F5C2E7", "#94E2D5", "#A6ADC8",
        ]
    )

    private static let solarizedANSI = [
        "#073642", "#DC322F", "#859900", "#B58900", "#268BD2", "#D33682", "#2AA198", "#EEE8D5",
        "#002B36", "#CB4B16", "#586E75", "#657B83", "#839496", "#6C71C4", "#93A1A1", "#FDF6E3",
    ]
}
