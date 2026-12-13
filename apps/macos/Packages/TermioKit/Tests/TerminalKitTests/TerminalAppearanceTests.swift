import AppKit
import SwiftTerm
@testable import TerminalKit
import TermioCore
import Testing

@Suite("TerminalAppearance")
struct TerminalAppearanceTests {
    @Test func defaults() {
        let appearance = TerminalAppearance()
        #expect(appearance.theme == .dracula)
        #expect(appearance.fontName == "SF Mono")
        #expect(appearance.fontSize == 13)
        #expect(appearance.cursorStyle == TerminalCursorStyle(shape: .block, blinking: true))
        #expect(appearance.scrollbackLines == 10_000)
        #expect(appearance.bellMode == .visual)
        #expect(appearance.optionAsMeta)
        #expect(TerminalKit.moduleName == "TerminalKit")
    }

    @Test func cursorStyleMapping() {
        #expect(TerminalCursorStyle(shape: .block, blinking: true).swiftTerm == .blinkBlock)
        #expect(TerminalCursorStyle(shape: .block, blinking: false).swiftTerm == .steadyBlock)
        #expect(TerminalCursorStyle(shape: .underline, blinking: true).swiftTerm == .blinkUnderline)
        #expect(TerminalCursorStyle(shape: .underline, blinking: false).swiftTerm == .steadyUnderline)
        #expect(TerminalCursorStyle(shape: .bar, blinking: true).swiftTerm == .blinkBar)
        #expect(TerminalCursorStyle(shape: .bar, blinking: false).swiftTerm == .steadyBar)
    }

    @MainActor @Test func unknownFontFallsBackToSystemMonospaced() {
        let font = TerminalAppearance(fontName: "No Such Font 123", fontSize: 15).resolvedFont
        #expect(font.pointSize == 15)
        #expect(font.isFixedPitch)
    }

    @MainActor @Test func applyThemeAndOptions() {
        let view = TerminalSessionView()
        var appearance = TerminalAppearance(theme: .nord, fontSize: 16)
        appearance.cursorStyle = TerminalCursorStyle(shape: .bar, blinking: false)
        appearance.bellMode = .none
        appearance.optionAsMeta = false
        view.apply(appearance)

        let terminal = view.terminalView
        #expect(view.terminalAppearance == appearance)
        #expect(sameRGB(terminal.nativeBackgroundColor, TerminalTheme.nord.background))
        #expect(sameRGB(terminal.nativeForegroundColor, TerminalTheme.nord.foreground))
        #expect(sameRGB(terminal.caretColor, TerminalTheme.nord.cursor))
        #expect(sameRGB(terminal.selectedTextBackgroundColor, TerminalTheme.nord.selection))
        #expect(terminal.font.pointSize == 16)
        #expect(terminal.terminalStateSnapshot().cursorStyle == .steadyBar)
        #expect(terminal.bellStyle == .none)
        #expect(!terminal.optionAsMetaKey)
    }

    @MainActor @Test func defaultThemeIsDracula() {
        let view = TerminalSessionView()
        #expect(sameRGB(view.terminalView.nativeBackgroundColor, TerminalTheme.dracula.background))
        #expect(view.terminalView.bellStyle == .visual)
    }

    @MainActor private func sameRGB(_ color: NSColor, _ expected: ThemeColor) -> Bool {
        guard let srgb = color.usingColorSpace(.sRGB) else { return false }
        func byte(_ value: CGFloat) -> Int { Int((value * 255).rounded()) }
        return byte(srgb.redComponent) == Int(expected.red)
            && byte(srgb.greenComponent) == Int(expected.green)
            && byte(srgb.blueComponent) == Int(expected.blue)
    }
}
