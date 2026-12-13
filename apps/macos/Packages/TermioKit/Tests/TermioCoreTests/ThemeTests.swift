@testable import TermioCore
import Testing

struct ThemeTests {
    @Test func catalogIDsAreUnique() {
        let ids = TerminalTheme.catalog.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(Set(TerminalTheme.catalog.map(\.name)).count == ids.count)
        #expect(ids.contains(TerminalTheme.defaultID))
    }

    @Test(arguments: TerminalTheme.catalog)
    func everyThemeHasSixteenANSIColours(_ theme: TerminalTheme) {
        #expect(theme.ansi.count == 16)
    }

    @Test func namedFallsBackToDracula() {
        #expect(TerminalTheme.named(nil).id == "dracula")
        #expect(TerminalTheme.named("no-such-theme").id == "dracula")
        #expect(TerminalTheme.named("nord").id == "nord")
        #expect(TerminalTheme.named("solarized-light") == TerminalTheme.solarizedLight)
    }

    @Test func darkAndLight() {
        #expect(!TerminalTheme.solarizedLight.isDark)
        for theme in TerminalTheme.catalog where theme.id != "solarized-light" {
            #expect(theme.isDark, "\(theme.id) should be dark")
        }
    }

    @Test(arguments: ["#000000", "#FFFFFF", "#1A2B3C", "#282A36"])
    func hexRoundTrip(_ hex: String) throws {
        let color = try #require(ThemeColor(hex: hex))
        #expect(color.hex == hex)
        #expect(color.description == hex)
    }

    @Test func hexParsing() throws {
        let color = try #require(ThemeColor(hex: "1a2b3c"))
        #expect(color == ThemeColor(red: 0x1A, green: 0x2B, blue: 0x3C))
        #expect(color.hex == "#1A2B3C")
    }

    // "+FFFFF" and "#-00000" are regressions: a sign must not pass as a hex digit.
    @Test(arguments: ["", "#", "#12345", "#1234567", "#GGGGGG", "##12345", "red", "+FFFFF", "#-00000", "#+00000"])
    func rejectsMalformedHex(_ hex: String) {
        #expect(ThemeColor(hex: hex) == nil)
    }

    @Test func luminanceBounds() {
        #expect(ThemeColor(red: 0, green: 0, blue: 0).luminance == 0)
        #expect(abs(ThemeColor(red: 255, green: 255, blue: 255).luminance - 1) < 0.000_1)
    }

    @Test func invalidColoursFallBack() {
        let theme = TerminalTheme(
            id: "fixture", name: "Fixture", background: "bad", foreground: "bad", cursor: "bad", selection: "#010203",
            ansi: Array(repeating: "bad", count: 16)
        )
        #expect(theme.background == ThemeColor(red: 0, green: 0, blue: 0))
        #expect(theme.foreground == ThemeColor(red: 255, green: 255, blue: 255))
        #expect(theme.cursor == theme.foreground)
        #expect(theme.selection == ThemeColor(red: 1, green: 2, blue: 3))
        #expect(theme.ansi.allSatisfy { $0 == ThemeColor(red: 128, green: 128, blue: 128) })
    }
}
