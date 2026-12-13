import SwiftUI
import TermioCore

/// The `+` page: a centred "Search hosts or tabs" field, recent sessions, and while typing a
/// palette of matching hosts, open tabs and a quick-connect row.
struct NewTabPage: View {
    @Environment(AppModel.self) private var model
    let tabID: UUID
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.top, 42)
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                recents
            } else {
                ScrollView { palette.padding(.top, 14) }
                    .frame(width: 718)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.base)
        .onAppear { focused = true }
        .onChange(of: model.searchFocusRequest) { focused = true }
    }

    private var searchField: some View {
        HStack {
            TextField("", text: $query, prompt: Text("Search hosts or tabs").foregroundStyle(Palette.textSearchPlaceholder))
                .textFieldStyle(.plain)
                .font(Typo.body)
                .foregroundStyle(.white)
                .focused($focused)
                .onSubmit(submit)
            Text("\u{2318}+K").font(Typo.caption).foregroundStyle(Palette.textSecondary)
        }
        .padding(.horizontal, 10)
        .frame(width: 718, height: 36)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Color(hex: 0x161828)))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.accent))
    }

    @ViewBuilder private var recents: some View {
        let recent = model.tabs.recents.filter { $0.target != .newTab }
        if recent.isEmpty {
            EmptyStateView(
                symbol: "bolt.horizontal.fill", title: "Recent sessions",
                message: "Sessions you open will be listed here.\nStart typing to find a host, or press \u{2318}K."
            )
            .padding(.bottom, 80)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Recent sessions").padding(.bottom, 6)
                ForEach(recent, id: \.self) { session in
                    PaletteRow(symbol: "clock.arrow.circlepath", title: session.title, subtitle: subtitle(for: session.target)) {
                        open(session.target, title: session.title)
                    }
                }
                Spacer()
            }
            .frame(width: 718)
            .padding(.top, 30)
        }
    }

    private var palette: some View {
        let hosts = HostQuery.search(model.snapshot.hosts.values, query: query, limit: 12)
        let tabs = model.tabs.tabs.filter { !$0.isNewTabPage && $0.displayTitle.localizedCaseInsensitiveContains(query) }
        let quick = QuickConnectTarget.parse(query)
        return VStack(alignment: .leading, spacing: 4) {
            if !hosts.isEmpty {
                header("Hosts")
                ForEach(hosts) { host in
                    PaletteRow(symbol: "server.rack", title: host.displayName, subtitle: HostQuery.subtitle(for: host, in: model.snapshot)) {
                        model.connect(host: host.id, in: tabID)
                    }
                }
            }
            if !tabs.isEmpty {
                header("Tabs")
                ForEach(tabs) { tab in
                    PaletteRow(symbol: "rectangle.on.rectangle", title: tab.displayTitle, subtitle: "Open tab") {
                        model.closeTab(tabID)
                        model.tabs.selection = .session(tab.id)
                    }
                }
            }
            if let quick {
                header("Quick connect")
                PaletteRow(symbol: "bolt.horizontal.fill", title: quick.title, subtitle: "ssh") {
                    model.quickConnect(query, in: tabID)
                }
            }
            if hosts.isEmpty, tabs.isEmpty, quick == nil {
                Text("No matches").font(Typo.body).foregroundStyle(Palette.textSecondary).padding(.top, 20)
            }
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(Typo.caption.weight(.semibold)).foregroundStyle(Palette.textSecondary).padding(.top, 10).padding(.leading, 4)
    }

    private func subtitle(for target: SessionTarget) -> String {
        if case let .host(_, hostID) = target, let host = model.snapshot.hosts[hostID] {
            return HostQuery.subtitle(for: host, in: model.snapshot)
        }
        return "ssh"
    }

    private func open(_ target: SessionTarget, title: String) {
        switch target {
        case let .host(_, hostID): model.connect(host: hostID, in: tabID)
        case let .quickConnect(quick): model.quickConnect(quick.title, in: tabID)
        case .newTab: break
        }
    }

    private func submit() {
        if let first = HostQuery.search(model.snapshot.hosts.values, query: query, limit: 1).first {
            model.connect(host: first.id, in: tabID)
        } else {
            model.quickConnect(query, in: tabID)
        }
    }
}

private struct PaletteRow: View {
    let symbol: String
    let title: String
    let subtitle: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconTile(symbol: symbol, fill: Palette.tileHost, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.bodyMedium).foregroundStyle(.white).lineLimit(1)
                    Text(subtitle).font(Typo.cardSubtitle).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(hovering ? Palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
