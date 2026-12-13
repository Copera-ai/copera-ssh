import Foundation

/// An sRGB colour parsed from `#RRGGBB`.
public struct ThemeColor: Hashable, Sendable, CustomStringConvertible {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else { return nil }
        red = UInt8((value >> 16) & 0xFF)
        green = UInt8((value >> 8) & 0xFF)
        blue = UInt8(value & 0xFF)
    }

    public var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
    public var description: String { hex }

    /// Relative luminance (0…1), used to tell light themes from dark ones.
    public var luminance: Double {
        func channel(_ value: UInt8) -> Double {
            let srgb = Double(value) / 255
            return srgb <= 0.039_28 ? srgb / 12.92 : pow((srgb + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }
}

/// A terminal colour scheme: background, foreground, cursor, selection and the 16 ANSI colours
/// (0–7 normal, 8–15 bright). Phase 5 hands it to `TerminalKit`.
public struct TerminalTheme: Identifiable, Hashable, Sendable {
    /// Stable identifier stored in `host.terminalTheme`; never shown.
    public var id: String
    public var name: String
    public var background: ThemeColor
    public var foreground: ThemeColor
    public var cursor: ThemeColor
    public var selection: ThemeColor
    public var ansi: [ThemeColor]

    public init(
        id: String, name: String, background: String, foreground: String, cursor: String, selection: String,
        ansi: [String]
    ) {
        precondition(ansi.count == 16, "a theme needs 16 ANSI colours")
        self.id = id
        self.name = name
        self.background = ThemeColor(hex: background) ?? ThemeColor(red: 0, green: 0, blue: 0)
        self.foreground = ThemeColor(hex: foreground) ?? ThemeColor(red: 255, green: 255, blue: 255)
        self.cursor = ThemeColor(hex: cursor) ?? self.foreground
        self.selection = ThemeColor(hex: selection) ?? self.foreground
        self.ansi = ansi.map { ThemeColor(hex: $0) ?? ThemeColor(red: 128, green: 128, blue: 128) }
    }

    public var isDark: Bool { background.luminance < 0.4 }
}
