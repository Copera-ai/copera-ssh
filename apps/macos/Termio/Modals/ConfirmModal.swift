import SwiftUI

/// Centred confirmation over a dimmed window: header with title and X, body with the message and
/// an optional item card, footer with Cancel and the (red) action. Escape, X, Cancel or a click on
/// the backdrop cancel.
struct ConfirmModal: View {
    @Environment(AppModel.self) private var model
    let request: ConfirmRequest
    @State private var working = false

    var body: some View {
        ZStack {
            Palette.backdrop
                .contentShape(Rectangle())
                .onTapGesture { cancel() }
            VStack(spacing: 0) {
                HStack {
                    Text(request.title).font(Typo.modalTitle).foregroundStyle(.white)
                    Spacer()
                    IconButton(symbol: "xmark", size: 28, symbolSize: 13, help: "Close") { cancel() }
                }
                .padding(.leading, 28)
                .padding(.trailing, 20)
                .frame(height: 75)
                .background(Palette.surface)

                VStack(alignment: .leading, spacing: 16) {
                    Text(request.message)
                        .font(Typo.body)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let item = request.item {
                        HStack(spacing: 12) {
                            IconTile(symbol: item.symbol, fill: item.fill)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(Typo.cardTitle).foregroundStyle(.white).lineLimit(1)
                                if let subtitle = item.subtitle {
                                    Text(subtitle).font(Typo.cardSubtitle).foregroundStyle(Palette.textSecondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: Metrics.cardHeight)
                        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Color(hex: 0x2C2F40)))
                    }
                    HStack(spacing: 10) {
                        Button("Cancel") { cancel() }
                            .buttonStyle(AppButtonStyle(kind: .ghost))
                            .keyboardShortcut(.cancelAction)
                        Spacer()
                        if let secondary = request.secondaryTitle, let action = request.secondaryAction {
                            Button(secondary) { run(action) }.buttonStyle(AppButtonStyle(kind: .secondary))
                        }
                        Button(request.confirmTitle) { run(request.action) }
                            .buttonStyle(AppButtonStyle(kind: request.confirmKind))
                            .keyboardShortcut(.defaultAction)
                    }
                    .padding(.top, 8)
                    .disabled(working)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .background(Palette.base)
            }
            .frame(width: 500)
            .clipShape(RoundedRectangle(cornerRadius: Radius.modal, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.modal, style: .continuous).strokeBorder(Palette.popoverBorder))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
        }
    }

    private func cancel() { model.confirm = nil }

    private func run(_ action: @escaping @MainActor () async -> Void) {
        working = true
        Task {
            model.confirm = nil
            await action()
        }
    }
}
