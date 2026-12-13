import SwiftUI
import TermioCore

/// Scrollable Hosts content: pinned breadcrumb, Groups and Hosts sections, empty states.
struct HostsContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let listing = model.listing
        let vaultIsEmpty = model.snapshot.hosts.isEmpty && model.snapshot.groups.isEmpty
        VStack(spacing: 0) {
            if model.location != nil {
                Breadcrumb(path: listing.breadcrumb)
                    .padding(.horizontal, Metrics.contentPadding)
                    .padding(.top, 22)
                    .padding(.bottom, 4)
            }
            if vaultIsEmpty {
                CreateHostEmptyState()
            } else if listing.groups.isEmpty, listing.hosts.isEmpty {
                emptyResult
            } else {
                GeometryReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if !listing.groups.isEmpty {
                                section("Groups") { groupGrid(listing.groups, width: proxy.size.width) }
                            }
                            if !listing.hosts.isEmpty {
                                section("Hosts") { hostGrid(listing.hosts, width: proxy.size.width) }
                            }
                        }
                        .padding(.horizontal, Metrics.contentPadding)
                        .padding(.top, model.location == nil ? 6 : 0)
                        .padding(.bottom, 30)
                    }
                    .scrollIndicators(.automatic)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.base)
    }

    @ViewBuilder private var emptyResult: some View {
        if !model.search.isEmpty || model.tagFilter != nil {
            EmptyStateView(symbol: "magnifyingglass", title: "No matches", message: "No host matches the search or tag filter.")
        } else {
            EmptyStateView(
                symbol: "square.grid.2x2.fill", title: "Add hosts to this group",
                message: "Hosts in a group share its SSH settings.\nSet a host's Parent Group to put it here."
            )
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle(text: title).padding(.leading, 1).frame(height: 24)
            content().padding(.top, 13)
        }
        .padding(.top, 12)
        .padding(.bottom, 18)
    }

    private func gridWidth(_ total: CGFloat) -> CGFloat { total - 2 * Metrics.contentPadding }

    private func groupGrid(_ groups: [HostGroup], width: CGFloat) -> some View {
        CardGrid(items: groups, singleColumn: model.gridMode == .list, width: gridWidth(width)) { group in
            ItemCard(
                symbol: "square.grid.2x2.fill", tileFill: Palette.tileGroup, title: group.name,
                subtitle: HostQuery.hostCountText(model.snapshot.hostCount(in: group.id)),
                subtitleColor: Palette.textGroupCount,
                isSelected: model.isPanelOpen && model.selection == group.id,
                onEdit: { model.openDetails(.group(group.id)) },
                onTap: { model.click(group: group.id) },
                onDoubleTap: nil
            )
            .contextMenu { GroupContextMenu(group: group) }
        }
    }

    private func hostGrid(_ hosts: [Host], width: CGFloat) -> some View {
        CardGrid(items: hosts, singleColumn: model.gridMode == .list, width: gridWidth(width)) { host in
            ItemCard(
                symbol: "server.rack", tileFill: Palette.tileHost, title: host.displayName,
                subtitle: HostQuery.subtitle(for: host, in: model.snapshot),
                isSelected: model.isPanelOpen && model.selection == host.id,
                onEdit: { model.openDetails(.host(host.id)) },
                onTap: { model.click(host: host.id) },
                onDoubleTap: { model.connect(host: host.id) }
            )
            .contextMenu { HostContextMenu(host: host) }
        }
    }
}

/// `All hosts › group › sub-group`: ancestors are links, the current level is grey.
struct Breadcrumb: View {
    @Environment(AppModel.self) private var model
    let path: [HostGroup]

    var body: some View {
        HStack(spacing: 8) {
            crumb("All hosts", target: nil, isCurrent: path.isEmpty)
            ForEach(Array(path.enumerated()), id: \.element.id) { index, group in
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.textSecondary)
                crumb(group.name, target: group.id, isCurrent: index == path.count - 1)
            }
            Spacer()
        }
        .font(Typo.body)
        .frame(height: 24)
    }

    @ViewBuilder
    private func crumb(_ title: String, target: ItemID?, isCurrent: Bool) -> some View {
        if isCurrent {
            Text(title).foregroundStyle(Color(hex: 0xC9CCD6)).lineLimit(1)
        } else {
            Button(title) { model.navigate(to: target) }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.link)
                .lineLimit(1)
                .linkCursor()
        }
    }
}

/// Empty vault: "Create host" with one address field and Continue (address-first creation).
struct CreateHostEmptyState: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @FocusState private var focused: Bool

    var body: some View {
        EmptyStateView(
            symbol: "server.rack", title: "Create host",
            message: "Save connection details as a host and connect with a double-click."
        ) {
            VStack(spacing: 20) {
                TextField("", text: $address, prompt: Text("Type IP or Hostname").foregroundStyle(Palette.textPlaceholder))
                    .textFieldStyle(.plain)
                    .font(Typo.body)
                    .foregroundStyle(.white)
                    .focused($focused)
                    .onSubmit(create)
                    .padding(.horizontal, 12)
                    .frame(height: Metrics.controlHeight)
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            .strokeBorder(focused ? Palette.accent : Palette.inputBorder)
                    )
                Button("Continue", action: create)
                    .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(width: 384)
            .padding(.top, 26)
        }
        .padding(.bottom, 60)
        .onAppear { focused = true }
    }

    private func create() {
        let value = address
        Task {
            if await model.createHost(address: value, parent: model.location) != nil { address = "" }
        }
    }
}
