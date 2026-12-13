import SSHTransport
import SwiftUI
import TermioCore

/// "Choose host" inside a pane: back, title + vault, `Local`, search, then the vault's hosts as
/// plain rows. A click connects this pane.
struct SFTPHostPicker: View {
    let workspace: SFTPWorkspace
    let pane: SFTPPane
    @State private var search = ""

    var body: some View {
        let snapshot = workspace.services.store.snapshot
        let hosts = SFTPHostList.filter(Array(snapshot.hosts.values), query: search)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                IconButton(symbol: "arrow.left", symbolSize: 14, help: "Back") { pane.isPicking = false }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Choose host").font(Typo.bodySemibold).foregroundStyle(.white)
                    Text(snapshot.vault.name).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                Button { workspace.openLocal(pane.side) } label: {
                    Label("Local", systemImage: "laptopcomputer")
                }
                .buttonStyle(AppButtonStyle(kind: .primary, height: 28))
            }
            .padding(.horizontal, 16)
            .frame(height: 58)
            .background(Palette.surface)

            InputField(icon: "magnifyingglass", placeholder: "Search hosts", text: $search, autoFocus: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Palette.surface)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    SectionTitle(text: "Hosts").padding(.horizontal, 8).padding(.bottom, 6)
                    if hosts.isEmpty {
                        Text(search.isEmpty ? "No hosts in this vault yet." : "No host matches \u{201C}\(search)\u{201D}.")
                            .font(Typo.body)
                            .foregroundStyle(Palette.textSecondary)
                            .padding(.horizontal, 8)
                    }
                    ForEach(hosts) { host in
                        SFTPHostRow(title: host.displayName, subtitle: HostQuery.subtitle(for: host, in: snapshot)) {
                            workspace.connect(pane.side, to: host)
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(Palette.base)
    }
}

private struct SFTPHostRow: View {
    let title: String
    let subtitle: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconTile(symbol: "server.rack", fill: Palette.tileHost)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.cardTitle).foregroundStyle(.white).lineLimit(1)
                    Text(subtitle).font(Typo.cardSubtitle).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 62)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(hovering ? Palette.searchFill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// The connecting column of a session tab, narrowed to the pane: header, track, then the prompt,
/// the username question or the failure (Close / Retry), and the log when shown.
struct SFTPConnectingView: View {
    let workspace: SFTPWorkspace
    let pane: SFTPPane
    let connector: SFTPConnector
    @State private var username = ""

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ConnectionHeader(
                        title: connector.host.displayName, endpoint: connector.endpoint, showsLogs: connector.showsLogs,
                        logLines: connector.logLines
                    ) { connector.showsLogs.toggle() }
                    ConnectionTrackView(track: connector.track)
                    content
                    if connector.showsLogs { ConnectionLogCard(lines: connector.logLines) }
                }
                .frame(width: min(ConnectingLayout.columnWidth, max(260, proxy.size.width - 48)))
                .frame(maxWidth: .infinity)
                .padding(.top, min(ConnectingLayout.topInset, proxy.size.height * 0.12))
                .padding(.bottom, 24)
            }
        }
        .background(Palette.sessionShell)
        .onChange(of: connector.broker.pending?.id) { _, _ in
            if case .hostKey = connector.broker.pending?.question { connector.sawHostKeyPrompt = true }
        }
        .animation(.fade, value: connector.status)
    }

    @ViewBuilder private var content: some View {
        switch connector.status {
        case .connecting:
            PromptCard(broker: connector.broker, keyLabel: connector.keyLabel, canSavePassword: false) { close() }
        case .needsUsername:
            VStack(alignment: .leading, spacing: 14) {
                ConnectionMessage(
                    title: "Username required",
                    detail: "This host has no username. Enter one to connect; it is saved to the host.", tint: .white
                )
                InputField(icon: "person.fill", placeholder: "Username", text: $username, autoFocus: true)
                    .onSubmit(saveUsername)
                HStack {
                    Button("Close") { close() }.buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                    Spacer()
                    Button("Continue & Save", action: saveUsername)
                        .buttonStyle(AppButtonStyle(kind: .primary))
                        .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        case let .failed(title, detail):
            VStack(alignment: .leading, spacing: 16) {
                ConnectionMessage(title: title, detail: detail)
                HStack {
                    Button("Close") { close() }.buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                    Spacer()
                    if !connector.showsLogs {
                        Button("Show logs") { connector.showsLogs = true }.buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                    }
                    Button("Retry") { pane.retry() }.buttonStyle(AppButtonStyle(kind: .primary))
                }
            }
        }
    }

    private func close() { workspace.close(pane.side) }

    private func saveUsername() {
        let name = username
        Task { await pane.continueWithUsername(name) }
    }
}
