import Foundation
import Observation
import TerminalKit
import TermioCore

/// Settings > Terminal, persisted in `UserDefaults` (device-local, not synced).
@MainActor
@Observable
final class TerminalPreferences {
    static let defaultScrollback = 40_000
    static let defaultKeepalive = 30

    var fontName: String { didSet { defaults.set(fontName, forKey: Keys.fontName) } }
    var fontSize: Double { didSet { defaults.set(fontSize, forKey: Keys.fontSize) } }
    /// Theme for hosts that do not pick one.
    var defaultThemeID: String { didSet { defaults.set(defaultThemeID, forKey: Keys.theme) } }
    var scrollbackLines: Int { didSet { defaults.set(scrollbackLines, forKey: Keys.scrollback) } }
    /// `ServerAliveInterval` in seconds; 0 turns keepalive off.
    var keepaliveInterval: Int { didSet { defaults.set(keepaliveInterval, forKey: Keys.keepalive) } }

    @ObservationIgnored private let defaults: UserDefaults

    private enum Keys {
        static let fontName = "terminal.fontName"
        static let fontSize = "terminal.fontSize"
        static let theme = "terminal.theme"
        static let scrollback = "terminal.scrollback"
        static let keepalive = "terminal.keepalive"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        fontName = defaults.string(forKey: Keys.fontName) ?? TerminalAppearance.defaultFontName
        let size = defaults.double(forKey: Keys.fontSize)
        fontSize = size > 0 ? size : TerminalAppearance.defaultFontSize
        defaultThemeID = defaults.string(forKey: Keys.theme) ?? TerminalTheme.defaultID
        let scrollback = defaults.integer(forKey: Keys.scrollback)
        scrollbackLines = scrollback > 0 ? scrollback : Self.defaultScrollback
        keepaliveInterval = defaults.object(forKey: Keys.keepalive) as? Int ?? Self.defaultKeepalive
    }

    /// The terminal look for a host (its own theme, else the default).
    func appearance(themeID: String?) -> TerminalAppearance {
        let theme = TerminalTheme.named(themeID ?? defaultThemeID)
        return TerminalAppearance(theme: theme, fontName: fontName, fontSize: fontSize, scrollbackLines: scrollbackLines)
    }
}
