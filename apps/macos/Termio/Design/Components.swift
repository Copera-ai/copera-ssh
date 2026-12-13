import SwiftUI

/// Rounded coloured square holding a white SF Symbol (host, group, key, fingerprint tiles).
struct IconTile: View {
    var symbol: String
    var fill: Color
    var size: CGFloat = Metrics.tileSize
    var symbolSize: CGFloat?

    var body: some View {
        RoundedRectangle(cornerRadius: size >= 36 ? Radius.tile : size * 0.27, style: .continuous)
            .fill(fill)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: symbolSize ?? size * 0.45, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

enum ButtonKind {
    case primary
    case secondary
    case secondaryOnShell
    case danger
    case ghost
}

/// The app's push button: 36 pt high, radius 8, semibold 14 pt.
struct AppButtonStyle: ButtonStyle {
    var kind: ButtonKind = .secondary
    var height: CGFloat = Metrics.controlHeight
    var fullWidth = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        AppButtonBody(configuration: configuration, kind: kind, height: height, fullWidth: fullWidth, isEnabled: isEnabled)
    }
}

private struct AppButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: ButtonKind
    let height: CGFloat
    let fullWidth: Bool
    let isEnabled: Bool
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(Typo.bodySemibold)
            .foregroundStyle(isEnabled ? foreground : Palette.textDisabled)
            .padding(.horizontal, 16)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(fill))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }

    private var foreground: Color { kind == .ghost ? Palette.textSecondary : .white }

    private var fill: Color {
        guard isEnabled else { return kind == .ghost ? .clear : Palette.hover }
        let active = configuration.isPressed || hovering
        switch kind {
        case .primary: return active ? Palette.accentHover : Palette.accent
        case .secondary: return active ? Palette.selected : Palette.secondaryButton
        case .secondaryOnShell: return active ? Palette.secondaryButton : Palette.secondaryButtonOnShell
        case .danger: return active ? Palette.danger.opacity(0.85) : Palette.danger
        case .ghost: return active ? Palette.hover : .clear
        }
    }
}

/// Small square icon button (pencil on cards, `...` and collapse in panel headers).
struct IconButton: View {
    var symbol: String
    var size: CGFloat = 28
    var symbolSize: CGFloat = 14
    var tint: Color = .white
    var help: String?
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                        .fill(hovering ? Color.white.opacity(0.08) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help ?? "")
    }
}

/// Section heading in grids and lists ("Groups", "Hosts", "Keys").
struct SectionTitle: View {
    var text: String

    var body: some View {
        Text(text)
            .font(Typo.sectionTitle)
            .foregroundStyle(Palette.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Centred empty state: tile, title, grey lines, optional content below.
struct EmptyStateView<Accessory: View>: View {
    var symbol: String
    var title: String
    var message: String
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Palette.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.06))
                )
                .frame(width: 60, height: 60)
                .overlay {
                    Image(systemName: symbol).font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                }
            Text(title).font(Typo.emptyTitle).foregroundStyle(.white).padding(.top, 22)
            Text(message)
                .font(Typo.body)
                .foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 10)
            accessory()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyStateView where Accessory == EmptyView {
    init(symbol: String, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}

/// A row of a custom dropdown or popover list: 40 pt, leading icon, trailing check or accessory.
struct MenuRow<Trailing: View>: View {
    var symbol: String?
    var title: String
    var subtitle: String?
    var isDisabled = false
    var tint: Color = .white
    var action: () -> Void
    @ViewBuilder var trailing: () -> Trailing
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 18)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Typo.body)
                    if let subtitle { Text(subtitle).font(Typo.caption).foregroundStyle(Palette.textSecondary) }
                }
                Spacer(minLength: 8)
                trailing()
            }
            .foregroundStyle(isDisabled ? Palette.textDisabled : tint)
            .padding(.horizontal, 12)
            .frame(height: subtitle == nil ? Metrics.menuRowHeight : 46)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(hovering && !isDisabled ? Palette.hover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering = $0 }
    }
}

extension MenuRow where Trailing == EmptyView {
    init(symbol: String?, title: String, subtitle: String? = nil, isDisabled: Bool = false, tint: Color = .white,
         action: @escaping () -> Void) {
        self.init(symbol: symbol, title: title, subtitle: subtitle, isDisabled: isDisabled, tint: tint, action: action) {
            EmptyView()
        }
    }
}

/// Surface of in-window dropdowns and popovers.
struct PopoverSurface: ViewModifier {
    var width: CGFloat?

    func body(content: Content) -> some View {
        content
            .padding(6)
            .frame(width: width)
            .background(RoundedRectangle(cornerRadius: Radius.popover, style: .continuous).fill(Palette.popover))
            .overlay(RoundedRectangle(cornerRadius: Radius.popover, style: .continuous).strokeBorder(Palette.popoverBorder))
            .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
    }
}

extension View {
    func popoverSurface(width: CGFloat? = nil) -> some View { modifier(PopoverSurface(width: width)) }

    /// Pointing-hand cursor for link-like controls.
    func linkCursor() -> some View {
        onHover { inside in
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
    }
}

/// Checkmark used in vault and option lists.
struct CheckBadge: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 16))
            .foregroundStyle(.white, Palette.accent)
    }
}
