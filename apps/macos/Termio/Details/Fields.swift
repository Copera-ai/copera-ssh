import SwiftUI
import TermioCore

/// A card in the details panel (surface fill, radius 12, 20 pt padding, optional title).
struct PanelCard<Content: View>: View {
    var title: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.fieldGap) {
            if let title {
                Text(title).font(Typo.bodySemibold).foregroundStyle(.white).padding(.bottom, 4)
            }
            content()
        }
        .padding(Metrics.panelCardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.surface))
    }
}

/// Outline used by every input: 36 pt, radius 8, 1 pt border (accent while focused).
struct FieldChrome: ViewModifier {
    var focused: Bool
    var hovering: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .frame(minHeight: Metrics.controlHeight)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(hovering && !focused ? Color.white.opacity(0.03) : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(focused ? Palette.accent : Palette.inputBorder, lineWidth: 1)
            )
    }
}

/// Text input with a leading icon. `placeholder` may describe an inherited value.
struct InputField: View {
    var icon: String?
    var placeholder: String
    @Binding var text: String
    var isSecure = false
    var multiline = false
    var autoFocus = false
    @FocusState private var focused: Bool
    @State private var hovering = false
    @State private var revealed = false

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(hovering || focused || !text.isEmpty ? Color(hex: 0xC9CCD6) : Palette.textPlaceholder)
                    .frame(width: 18)
            }
            Group {
                if isSecure, !revealed {
                    SecureField("", text: $text, prompt: prompt)
                } else if multiline {
                    TextField("", text: $text, prompt: prompt, axis: .vertical).lineLimit(1...5)
                } else {
                    TextField("", text: $text, prompt: prompt)
                }
            }
            .textFieldStyle(.plain)
            .font(Typo.body)
            .foregroundStyle(.white)
            .focused($focused)
            .padding(.vertical, multiline ? 9 : 0)
            if isSecure {
                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye" : "eye.slash")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.textSecondary)
                }
                .buttonStyle(.plain)
                .help(revealed ? "Hide" : "Show")
            }
        }
        .modifier(FieldChrome(focused: focused, hovering: hovering))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onHover { hovering = $0 }
        .onAppear { if autoFocus { focused = true } }
    }

    private var prompt: Text { Text(placeholder).foregroundStyle(Palette.textPlaceholder) }
}

/// A row that opens something (key picker, theme list): icon, value or placeholder, chevron.
struct PickerRow: View {
    var symbol: String
    var placeholder: String
    var value: String?
    var onClear: (() -> Void)?
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(value == nil ? Palette.textPlaceholder : Color(hex: 0xC9CCD6))
                    .frame(width: 18)
                Text(value ?? placeholder)
                    .font(Typo.body)
                    .foregroundStyle(value == nil ? Palette.textPlaceholder : .white)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let onClear, value != nil {
                    IconButton(symbol: "xmark.circle.fill", size: 20, symbolSize: 12, tint: Palette.textSecondary, help: "Remove") {
                        onClear()
                    }
                } else {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.textSecondary)
                }
            }
            .modifier(FieldChrome(focused: false, hovering: hovering))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Type-ahead with an inline suggestion list and a `Create "x"` row (Parent Group, Tags).
struct TypeAheadField: View {
    struct Option: Identifiable, Hashable {
        var id: String
        var title: String
        var detail: String?
    }

    var icon: String
    var placeholder: String
    var options: [Option]
    var createLabel: String
    @Binding var query: String
    var onPick: (Option) -> Void
    var onCreate: (String) -> Void
    var onFocusChange: (Bool) -> Void = { _ in }
    @FocusState private var focused: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(focused || hovering ? Color(hex: 0xC9CCD6) : Palette.textPlaceholder)
                    .frame(width: 18)
                TextField("", text: $query, prompt: Text(placeholder).foregroundStyle(Palette.textPlaceholder))
                    .textFieldStyle(.plain)
                    .font(Typo.body)
                    .foregroundStyle(.white)
                    .focused($focused)
                    .onSubmit(submit)
                    .onExitCommand { query = ""; focused = false }
            }
            .modifier(FieldChrome(focused: focused, hovering: hovering))
            .onHover { hovering = $0 }
            if focused {
                suggestions
            }
        }
        .onChange(of: focused) { onFocusChange(focused) }
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var filtered: [Option] {
        trimmed.isEmpty ? options : options.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
    }

    @ViewBuilder private var suggestions: some View {
        let exact = options.contains { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }
        let rows = Array(filtered.prefix(8))
        if !rows.isEmpty || (!trimmed.isEmpty && !exact) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { option in
                    MenuRow(symbol: nil, title: option.title, subtitle: option.detail) {
                        onPick(option)
                        query = ""
                        focused = false
                    }
                }
                if !trimmed.isEmpty, !exact {
                    MenuRow(symbol: "plus", title: "\(createLabel) \u{201C}\(trimmed)\u{201D}", tint: Palette.link) {
                        submit()
                    }
                }
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: Radius.popover, style: .continuous).fill(Palette.base))
            .overlay(RoundedRectangle(cornerRadius: Radius.popover, style: .continuous).strokeBorder(Palette.inputBorder))
        }
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        if let match = options.first(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            onPick(match)
        } else {
            onCreate(trimmed)
        }
        query = ""
    }
}

/// A tag chip with a remove button.
struct TagChip: View {
    let tag: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(tag).font(.system(size: 13)).foregroundStyle(.white).lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.7))
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .frame(height: 22)
        .background(Capsule().fill(Palette.chip))
    }
}

/// Simple wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Small preview of a terminal theme: three fake text lines on its background.
struct ThemeThumbnail: View {
    let theme: TerminalTheme
    var showsPalette = false

    var body: some View {
        let colors = theme.ansi
        VStack(alignment: .leading, spacing: 5) {
            line([colors[2], colors[2], colors[4]], widths: [18, 14, 10])
            line([theme.foreground, colors[5]], widths: [26, 12])
            line([colors[6], theme.foreground, colors[3]], widths: [10, 16, 8])
            Spacer(minLength: 0)
            if showsPalette {
                HStack(spacing: 0) { ForEach(0..<8, id: \.self) { colors[$0].swiftUI.frame(height: 4) } }
                    .padding(.horizontal, -8)
                    .padding(.bottom, -6)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(width: 72, height: 48, alignment: .topLeading)
        .background(theme.background.swiftUI)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
    }

    private func line(_ colors: [ThemeColor], widths: [CGFloat]) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(zip(colors, widths).enumerated()), id: \.offset) { _, pair in
                Capsule().fill(pair.0.swiftUI).frame(width: pair.1, height: 3)
            }
        }
    }
}

extension ThemeColor {
    var swiftUI: Color {
        Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }
}
