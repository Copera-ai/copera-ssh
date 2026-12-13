import AppKit
import SwiftUI
import TermioCore

/// The Settings window (⌘,): Account, Terminal and Updates.
struct SettingsView: View {
    let preferences: TerminalPreferences
    var account: AccountModel?
    var updater: Updater?
    /// The open tab, remembered between openings (also set by the DEBUG `settings <tab>` command).
    @AppStorage("settings.tab") private var tab = "terminal"

    var body: some View {
        TabView(selection: $tab) {
            if let account {
                AccountSettingsPane(account: account)
                    .tabItem { Label("Account", systemImage: "person.crop.circle") }
                    .tag("account")
            }
            TerminalSettingsPane(preferences: preferences)
                .tabItem { Label("Terminal", systemImage: "apple.terminal") }
                .tag("terminal")
            if let updater {
                UpdatesSettingsPane(updater: updater)
                    .tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
                    .tag("updates")
            }
        }
        .frame(width: 560, height: 600)
        .preferredColorScheme(.dark)
    }
}

private struct TerminalSettingsPane: View {
    @Bindable var preferences: TerminalPreferences
    private let fonts = MonospacedFonts.families()
    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    var body: some View {
        Form {
            Section("Font") {
                Picker("Family", selection: $preferences.fontName) {
                    ForEach(fontChoices, id: \.self) { Text($0).tag($0) }
                }
                Stepper(value: $preferences.fontSize, in: 9 ... 32, step: 1) {
                    LabeledContent("Text size", value: "\(Int(preferences.fontSize)) pt")
                }
                Text("The quick brown fox jumps over the lazy dog 0123456789")
                    .font(.custom(preferences.fontName, size: preferences.fontSize))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            Section("Default theme") {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(TerminalTheme.catalog) { theme in
                        ThemeChoice(theme: theme, isSelected: theme.id == preferences.defaultThemeID) {
                            preferences.defaultThemeID = theme.id
                        }
                    }
                }
                .padding(.vertical, 4)
                Text("Hosts with their own theme keep it.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Session") {
                LabeledContent("Scrollback") {
                    TextField("", value: $preferences.scrollbackLines, format: .number)
                        .frame(width: 90)
                        .multilineTextAlignment(.trailing)
                    Text("lines").foregroundStyle(.secondary)
                }
                LabeledContent("Keepalive interval") {
                    TextField("", value: $preferences.keepaliveInterval, format: .number)
                        .frame(width: 90)
                        .multilineTextAlignment(.trailing)
                    Text("seconds").foregroundStyle(.secondary)
                }
                Text("Keepalive applies to new connections; 0 turns it off.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: preferences.scrollbackLines) { _, value in
            if value < 0 { preferences.scrollbackLines = 0 }
        }
        .onChange(of: preferences.keepaliveInterval) { _, value in
            if value < 0 { preferences.keepaliveInterval = 0 }
        }
    }

    /// Installed monospaced families, plus the current one if it is not installed.
    private var fontChoices: [String] {
        fonts.contains(preferences.fontName) ? fonts : [preferences.fontName] + fonts
    }
}

private struct ThemeChoice: View {
    let theme: TerminalTheme
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ThemeThumbnail(theme: theme, showsPalette: true)
                Text(theme.name).font(.caption).foregroundStyle(.primary)
            }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(isSelected ? Palette.accent : .clear, lineWidth: 2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Installed font families whose regular face is fixed-pitch.
enum MonospacedFonts {
    static func families() -> [String] {
        let manager = NSFontManager.shared
        return manager.availableFontFamilies.filter { family in
            guard let font = NSFont(name: family, size: 13) ?? manager.font(withFamily: family, traits: [], weight: 5, size: 13)
            else { return false }
            return font.isFixedPitch
        }
        .sorted()
    }
}
