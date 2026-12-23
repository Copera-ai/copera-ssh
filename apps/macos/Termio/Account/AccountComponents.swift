import AppKit
import SwiftUI
import TermioCore
import UniformTypeIdentifiers

/// The centred card every gate screen sits in: tile, title, message, then the screen's content.
struct GateCard<Content: View>: View {
    var symbol: String
    var title: String
    var message: String?
    var width: CGFloat = 420
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            IconTile(symbol: symbol, fill: Palette.tileHost, size: 52)
            Text(title)
                .font(Typo.heading)
                .foregroundStyle(Palette.textPrimary)
                .multilineTextAlignment(.center)
                .padding(.top, 18)
            if let message {
                Text(message)
                    .font(Typo.body)
                    .foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            VStack(spacing: Metrics.fieldGap) { content() }
                .padding(.top, 24)
        }
        .padding(32)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: Radius.modal, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: Radius.modal, style: .continuous).strokeBorder(Palette.popoverBorder))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
    }
}

/// Inline error line under a form (red text, warning glyph).
struct AccountErrorLine: View {
    var text: String?

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(Typo.caption)
                .foregroundStyle(Palette.dangerText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Blue text button ("Create an account", "Back").
struct LinkButton: View {
    var title: String
    var tint: Color = Palette.link
    var action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(Typo.caption.weight(.semibold))
            .foregroundStyle(tint)
            .linkCursor()
    }
}

/// Primary button label that shows a spinner while `busy`.
struct BusyLabel: View {
    var title: String
    var busy: Bool

    var body: some View {
        HStack(spacing: 8) {
            if busy { ProgressView().controlSize(.small).tint(.white) }
            Text(title)
        }
    }
}

/// The recovery key as a grid of numbered, monospaced groups.
struct RecoveryKeyGrid: View {
    let recoveryKey: String
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(Array(AccountCopy.groups(of: recoveryKey).enumerated()), id: \.offset) { index, group in
                VStack(spacing: 2) {
                    Text("\(index + 1)").font(.system(size: 10)).foregroundStyle(Palette.textSecondary)
                    Text(group)
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Palette.textPrimary)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).fill(Palette.surface))
            }
        }
    }
}

/// Copy and "Save as file…" for a recovery key on screen.
struct RecoveryKeyActions: View {
    let recoveryKey: String
    let account: AccountModel

    var body: some View {
        HStack(spacing: Metrics.fieldGap) {
            Button { copy() } label: { Label("Copy", systemImage: "doc.on.doc") }
                .buttonStyle(AppButtonStyle(kind: .secondary, fullWidth: true))
            Button { RecoveryKeyFile.save(recoveryKey) } label: { Label("Save as file\u{2026}", systemImage: "square.and.arrow.down") }
                .buttonStyle(AppButtonStyle(kind: .secondary, fullWidth: true))
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(recoveryKey, forType: .string)
        account.notice = "Recovery key copied."
    }
}

/// Writes the recovery key to a plain-text file the user picks.
enum RecoveryKeyFile {
    @MainActor
    static func save(_ recoveryKey: String) {
        let product = AppBrand.displayName()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(product) Recovery Key.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = """
        \(product) recovery key

        \(recoveryKey)

        Keep this file somewhere safe and offline. Whoever has this key and can sign in to your Copera account can open your vaults.
        Created \(Date().formatted(date: .abbreviated, time: .omitted)).

        """
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// Spinner with a grey line under it.
struct WaitingLine: View {
    var text: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(Typo.body).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

/// A six-digit pairing code split in two ("482 913").
struct PairingCodeText: View {
    var code: String

    var body: some View {
        Text(Self.format(code))
            .font(.system(size: 40, weight: .bold, design: .monospaced))
            .foregroundStyle(Palette.textPrimary)
            .kerning(4)
            .textSelection(.enabled)
            .padding(.vertical, 8)
    }

    static func format(_ code: String) -> String {
        let digits = code.filter { !$0.isWhitespace }
        guard digits.count == 6 else { return code }
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }
}
