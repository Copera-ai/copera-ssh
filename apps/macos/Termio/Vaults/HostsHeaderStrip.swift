import SwiftUI
import TermioCore

/// Header strip of the Hosts screen: search / quick-connect field, then the toolbar row.
struct HostsHeaderStrip: View {
    @Environment(AppModel.self) private var model
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            SearchField(
                text: $model.search,
                placeholder: "Find a host or ssh user@hostname\u{2026}",
                focused: $searchFocused
            ) {
                submit()
            }
            .padding(.top, 10)
            .padding(.leading, 9)
            .padding(.trailing, 8)

            HStack(spacing: 0) {
                SplitButton(title: "New host", menu: .newHostMenu) { model.startNewHost() }
                MembersButton().padding(.leading, 10)
                Spacer()
                ViewAndSortControls {
                    Button { model.overlay = model.overlay == .tagFilter ? nil : .tagFilter } label: {
                        ToolbarIcon(symbol: "tag.fill", isActive: model.tagFilter != nil, help: "Filter by tag")
                    }
                    .buttonStyle(.plain)
                    .overlayAnchor(.tagFilter)
                }
            }
            .padding(.leading, 13)
            .padding(.trailing, 14)
            .frame(height: Metrics.headerStripHeight - 10 - Metrics.searchHeight)
        }
        .frame(height: Metrics.headerStripHeight)
        .background(Palette.surface)
        .onChange(of: model.searchFocusRequest, initial: true) { searchFocused = true }
    }

    private func submit() {
        let text = model.search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let matches = model.listing.hosts
        if matches.count == 1, let only = matches.first, !text.contains("@"), !text.hasPrefix("ssh ") {
            model.connect(host: only.id)
        } else if model.quickConnect(text) {
            model.search = ""
        }
    }
}

/// Rounded search field with the inline Connect button (disabled while empty).
struct SearchField: View {
    @Binding var text: String
    let placeholder: String
    var focused: FocusState<Bool>.Binding
    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Palette.textSearchPlaceholder))
                .textFieldStyle(.plain)
                .font(Typo.body)
                .foregroundStyle(.white)
                .focused(focused)
                .onSubmit(onSubmit)
                .onExitCommand { text = "" }
            Button("Connect", action: onSubmit)
                .font(.system(size: 13, weight: .semibold))
                .buttonStyle(InlineConnectStyle(enabled: !text.trimmingCharacters(in: .whitespaces).isEmpty))
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.leading, 12)
        .padding(.trailing, 5)
        .frame(height: Metrics.searchHeight)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.searchFill))
    }
}

private struct InlineConnectStyle: ButtonStyle {
    let enabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? .white : Palette.textDisabled)
            .frame(width: 76, height: 26)
            .background(
                RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                    .fill(enabled ? (configuration.isPressed ? Palette.accentHover : Palette.accent) : Palette.hover)
            )
    }
}

/// "Members" for the current shared vault (signed in only).
struct MembersButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let vault = model.store.vaults.first { $0.id == model.store.currentVaultID }
        if let account = model.account, account.isReady, let vault, vault.kind == .shared {
            Button {
                model.sharing.open(.members(vault.id), account: account)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "person.2.fill").font(.system(size: 12, weight: .semibold))
                    Text("Members")
                }
            }
            .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
            .help("People who can open \(vault.name)")
        }
    }
}
