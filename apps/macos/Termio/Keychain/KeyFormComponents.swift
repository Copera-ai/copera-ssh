import SwiftUI

/// Pill-shaped segmented control used by the key forms (`Paste | Import | Generate`, key types).
struct SegmentedBar<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var height: CGFloat = 28

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let selected = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(Typo.body)
                        .foregroundStyle(selected ? .white : Color(hex: 0xC9CCD6))
                        .frame(maxWidth: .infinity, minHeight: height - 4)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                                .fill(selected ? Palette.accent : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.secondaryButton))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.inputBorder))
    }
}

/// A label with a trailing switch (Save passphrase).
struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool
    var isDisabled = false

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title).font(Typo.body).foregroundStyle(isDisabled ? Palette.textDisabled : .white)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .tint(Palette.accent)
        .disabled(isDisabled)
        .frame(height: 28)
    }
}

/// Red inline error under a form.
struct FormErrorLine: View {
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill")
        }
        .font(Typo.caption)
        .foregroundStyle(Palette.dangerText)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Small caption above a control ("Key type", "Key size (bits)").
struct FieldCaption: View {
    let text: String

    var body: some View {
        Text(text).font(Typo.caption).foregroundStyle(Palette.textSecondary)
    }
}

/// Runs slow key work (bcrypt, Argon2, RSA generation) off the main actor.
enum KeyWork {
    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, any Error> {
        await Task.detached(priority: .userInitiated) {
            Result { try work() }
        }.value
    }
}
