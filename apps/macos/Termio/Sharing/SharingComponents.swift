import APIKit
import SwiftUI
import SyncKit
import TermioCore

/// In-window modal used by the sharing screens (same shape as `ConfirmModal`): dimmed backdrop,
/// header with title and X, body, footer.
struct SharingModalCard<Content: View, Footer: View>: View {
    var title: String
    var width: CGFloat = 500
    /// A click on the backdrop closes (off while a flow is running).
    var closesOnBackdrop = true
    var onClose: () -> Void
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        ZStack {
            Palette.backdrop
                .contentShape(Rectangle())
                .onTapGesture { if closesOnBackdrop { onClose() } }
            VStack(spacing: 0) {
                HStack {
                    Text(title).font(Typo.modalTitle).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    IconButton(symbol: "xmark", size: 28, symbolSize: 13, help: "Close", action: onClose)
                }
                .padding(.leading, 28)
                .padding(.trailing, 20)
                .frame(height: 75)
                .background(Palette.surface)

                VStack(alignment: .leading, spacing: 16) {
                    content()
                    HStack(spacing: 10) { footer() }.padding(.top, 8)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.base)
            }
            .frame(width: width)
            .clipShape(RoundedRectangle(cornerRadius: Radius.modal, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.modal, style: .continuous).strokeBorder(Palette.popoverBorder))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
        }
    }
}

/// Grey explanatory paragraph.
struct SharingText: View {
    var text: String
    var color: Color = Palette.textSecondary

    init(_ text: String, color: Color = Palette.textSecondary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text).font(Typo.body).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

/// The account's last error, shown inside a sharing modal.
struct SharingErrorText: View {
    let account: AccountModel

    var body: some View {
        if let error = account.error {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(Typo.caption)
                .foregroundStyle(Palette.dangerText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Spinner with a line of text (waiting states).
struct SharingProgress: View {
    var text: String

    var body: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(text).font(Typo.bodyMedium).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }
}

/// Large result line with a symbol (completed / closed / failed).
struct SharingOutcome: View {
    var symbol: String
    var tint: Color
    var title: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 22, weight: .semibold)).foregroundStyle(tint)
            Text(title).font(Typo.bodySemibold).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The 6-digit comparison code, in two groups of three.
struct CodeDigits: View {
    let code: String

    var body: some View {
        let digits = Array(code.filter(\.isNumber))
        let groups = stride(from: 0, to: digits.count, by: 3).map { Array(digits[$0..<min($0 + 3, digits.count)]) }
        HStack(spacing: 18) {
            ForEach(groups.indices, id: \.self) { index in
                HStack(spacing: 6) {
                    ForEach(groups[index].indices, id: \.self) { position in
                        Text(String(groups[index][position]))
                            .font(.system(size: 30, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 56)
                            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.surface))
                            .overlay(
                                RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.inputBorder)
                            )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Code \(String(digits))")
    }
}

/// Key status of a member: Verified (codes compared), Unverified (trusted on first use), Key
/// changed (warning), Not set up yet, You.
struct KeyStatusBadge: View {
    let status: VaultMemberInfo.KeyStatus
    var name: String

    var body: some View {
        let (symbol, text, tint) = style
        Label(text, systemImage: symbol)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(tint.opacity(0.14)))
            .fixedSize()
            .help(help)
    }

    private var style: (String, String, Color) {
        switch status {
        case .verified: ("checkmark.seal.fill", "Verified", Palette.success)
        case .keyChanged: ("exclamationmark.triangle.fill", "Key changed", Palette.warning)
        case .unverified: ("questionmark.circle", "Unverified", Palette.textSecondary)
        case .notSetUp: ("hourglass", "Not set up", Palette.textSecondary)
        case .me: ("person.fill", "You", Palette.accentHover)
        }
    }

    private var help: String {
        switch status {
        case .verified: "You compared security codes with \(name)."
        case .keyChanged: "\(name)'s security key changed. Nothing new is shared with them until you compare codes again."
        case .unverified: "\(name)'s key was trusted when first used. Compare security codes to verify it."
        case .notSetUp: "\(name) has not set up \(AppBrand.displayName()) yet. They get access once they do."
        case .me: "This is you."
        }
    }
}

/// Banner tone.
enum BannerTone {
    case info
    case warning
    case danger

    var tint: Color {
        switch self {
        case .info: Palette.accentHover
        case .warning: Palette.warning
        case .danger: Palette.dangerText
        }
    }
}

/// Strip above the content: icon, title, message, optional actions and close button.
struct SharingBanner<Actions: View>: View {
    var symbol: String
    var tone: BannerTone
    var title: String
    var message: String?
    var onDismiss: (() -> Void)?
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(tone.tint).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typo.bodySemibold).foregroundStyle(.white)
                if let message {
                    Text(message).font(Typo.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            actions()
            if let onDismiss {
                IconButton(symbol: "xmark", size: 24, symbolSize: 11, tint: Palette.textSecondary, help: "Dismiss", action: onDismiss)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(tone.tint.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(tone.tint.opacity(0.35)))
    }
}

extension SharingBanner where Actions == EmptyView {
    init(symbol: String, tone: BannerTone, title: String, message: String?, onDismiss: (() -> Void)? = nil) {
        self.init(symbol: symbol, tone: tone, title: title, message: message, onDismiss: onDismiss) { EmptyView() }
    }
}

extension View {
    /// Text field look used by the sharing modals (36 pt, surface fill, 1 pt outline).
    func sharingFieldStyle() -> some View {
        textFieldStyle(.plain)
            .font(Typo.body)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: Metrics.controlHeight)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.inputBorder))
    }
}
