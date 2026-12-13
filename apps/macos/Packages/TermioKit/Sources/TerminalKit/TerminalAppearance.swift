import AppKit
import SwiftTerm
import TermioCore

/// Cursor shape and blink, mapped onto SwiftTerm's `CursorStyle`.
public struct TerminalCursorStyle: Sendable, Equatable, Hashable {
    public enum Shape: String, Sendable, CaseIterable {
        case block, underline, bar
    }

    public var shape: Shape
    public var blinking: Bool

    public init(shape: Shape = .block, blinking: Bool = true) {
        self.shape = shape
        self.blinking = blinking
    }

    public static let `default` = TerminalCursorStyle()

    var swiftTerm: CursorStyle {
        switch (shape, blinking) {
        case (.block, true): .blinkBlock
        case (.block, false): .steadyBlock
        case (.underline, true): .blinkUnderline
        case (.underline, false): .steadyUnderline
        case (.bar, true): .blinkBar
        case (.bar, false): .steadyBar
        }
    }
}

/// What happens when the remote program rings the bell (BEL).
public enum TerminalBellMode: String, Sendable, CaseIterable {
    /// Ignored; `onBell` is not called.
    case none
    /// System beep, then `onBell`.
    case sound
    /// No sound: the view flashes and `onBell` is called (e.g. to badge the tab).
    case visual
}

/// Everything about how a terminal looks and reacts that is not session state.
public struct TerminalAppearance: Sendable, Equatable {
    public static let defaultFontName = "SF Mono"
    public static let defaultFontSize: Double = 13
    public static let defaultScrollbackLines = 10_000

    public var theme: TerminalTheme
    public var fontName: String
    public var fontSize: Double
    public var cursorStyle: TerminalCursorStyle
    public var scrollbackLines: Int
    public var bellMode: TerminalBellMode
    /// Option sends ESC-prefixed keys (Meta) instead of composing characters.
    public var optionAsMeta: Bool

    public init(
        theme: TerminalTheme = .dracula,
        fontName: String = Self.defaultFontName,
        fontSize: Double = Self.defaultFontSize,
        cursorStyle: TerminalCursorStyle = .default,
        scrollbackLines: Int = Self.defaultScrollbackLines,
        bellMode: TerminalBellMode = .visual,
        optionAsMeta: Bool = true
    ) {
        self.theme = theme
        self.fontName = fontName
        self.fontSize = fontSize
        self.cursorStyle = cursorStyle
        self.scrollbackLines = scrollbackLines
        self.bellMode = bellMode
        self.optionAsMeta = optionAsMeta
    }

    /// The named font, or the system monospaced font when it is not installed.
    @MainActor
    public var resolvedFont: NSFont {
        let size = CGFloat(max(fontSize, 1))
        return NSFont(name: fontName, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    var swiftTermBellStyle: BellStyle {
        switch bellMode {
        case .none: .none
        case .sound: .sound
        case .visual: .visual
        }
    }
}

extension ThemeColor {
    var swiftTerm: SwiftTerm.Color {
        // SwiftTerm stores 16-bit channels; red8 scales 0…255 up.
        SwiftTerm.Color(red8: UInt16(red), green8: UInt16(green), blue8: UInt16(blue))
    }

    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }
}
