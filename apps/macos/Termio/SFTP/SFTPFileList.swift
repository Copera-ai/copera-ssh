import AppKit
import SFTPKit
import SwiftUI
import UniformTypeIdentifiers

/// Fixed widths of the right-hand columns; Name takes the rest.
enum SFTPColumns {
    static let date: CGFloat = 150
    static let size: CGFloat = 84
    static let kind: CGFloat = 104
    static let rowHeight: CGFloat = 40
    static let headerHeight: CGFloat = 43
}

/// Column headers (click to sort), the `..` row and one 40 pt row per entry. Rows drag to the
/// other pane; the list (and each folder row) accepts drops from the other pane and from Finder.
struct SFTPFileList: View {
    let workspace: SFTPWorkspace
    let pane: SFTPPane
    @Bindable var browser: BrowserModel
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if browser.canGoUp {
                            SFTPParentRow { Task { await browser.goUp() } }
                        }
                        ForEach(browser.visibleEntries) { entry in
                            SFTPFileRow(workspace: workspace, pane: pane, browser: browser, entry: entry)
                        }
                    }
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
                    // The empty part of the list: a click clears the selection, right-click its menu.
                    .background {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                browser.selection.removeAll()
                                pane.renamingID = nil
                            }
                            .contextMenu { SFTPNativeMenu(workspace: workspace, side: pane.side, context: .empty, rowID: nil) }
                    }
                }
                .scrollIndicators(.automatic)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SFTPSpace.name)) } action: { pane.listFrame = $0 }
            .background(Palette.base)
            .opacity(browser.isLoading ? 0.6 : 1)
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.accent, lineWidth: 2).padding(2).allowsHitTesting(false)
                }
            }
            .onDrop(of: SFTPDrop.types, isTargeted: $dropTargeted) { providers in
                SFTPDrop.load(providers) { workspace.drop(paths: $0, from: $1, onto: pane.side) }
                return true
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            headerCell(.name).frame(maxWidth: .infinity)
            headerCell(.date).frame(width: SFTPColumns.date)
            headerCell(.size).frame(width: SFTPColumns.size)
            headerCell(.kind).frame(width: SFTPColumns.kind)
        }
        .frame(height: SFTPColumns.headerHeight)
        .background(Palette.base)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.divider).frame(height: 1) }
    }

    private func headerCell(_ key: BrowserSort.Key) -> some View {
        Button { browser.sort = SFTPSortHeader.toggled(browser.sort, by: key) } label: {
            HStack(spacing: 4) {
                Text(SFTPSortHeader.title(key)).font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                Spacer(minLength: 2)
                if browser.sort.key == key {
                    Image(systemName: browser.sort.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            .padding(.leading, key == .name ? 20 : 12)
            .padding(.trailing, 10)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if key != .kind { Rectangle().fill(Palette.divider).frame(width: 1) }
        }
    }
}

/// The `..` row: opens the parent folder.
private struct SFTPParentRow: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill").font(.system(size: 18)).foregroundStyle(SFTPColors.folder).frame(width: 22)
            Text("..").font(.system(size: 13)).foregroundStyle(.white)
            Spacer()
        }
        .padding(.leading, 20)
        .frame(height: SFTPColumns.rowHeight)
        .background(hovering ? SFTPColors.rowHover : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: action)
        .help("Parent folder")
    }
}

/// One entry: icon, name (filter match highlighted) with permissions under it, date, size, kind.
private struct SFTPFileRow: View {
    let workspace: SFTPWorkspace
    let pane: SFTPPane
    let browser: BrowserModel
    let entry: FileEntry
    @State private var hovering = false
    @State private var dropTargeted = false
    @FocusState private var renameFocused: Bool

    var body: some View {
        let selected = browser.selection.contains(entry.id) || pane.contextRowID == entry.id
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: SFTPFormat.symbol(entry))
                    .font(.system(size: 18))
                    .foregroundStyle(entry.isNavigable ? SFTPColors.folder : .white)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    if pane.renamingID == entry.id {
                        renameField
                    } else {
                        Text(nameText).font(.system(size: 13)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                    }
                    Text(SFTPFormat.permissionsLine(entry))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.leading, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            cell(SFTPFormat.date(entry.modified)).frame(width: SFTPColumns.date, alignment: .leading)
            cell(SFTPFormat.size(entry)).frame(width: SFTPColumns.size, alignment: .leading)
            cell(SFTPFormat.kind(entry)).frame(width: SFTPColumns.kind, alignment: .leading)
        }
        .frame(height: SFTPColumns.rowHeight)
        .background(selected ? SFTPColors.selection : (hovering || dropTargeted ? SFTPColors.rowHover : .clear))
        .overlay {
            if dropTargeted { Rectangle().strokeBorder(Palette.accent, lineWidth: 1.5).allowsHitTesting(false) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .gesture(TapGesture(count: 2).onEnded { workspace.open(entry, in: pane.side) })
        .simultaneousGesture(TapGesture().onEnded {
            let flags = NSEvent.modifierFlags
            pane.click(entry, command: flags.contains(.command), shift: flags.contains(.shift))
        })
        .contextMenu { SFTPNativeMenu(workspace: workspace, side: pane.side, context: .row, rowID: entry.id) }
        .onDrag {
            let ordered = browser.visibleEntries.map(\.id)
            let paths = SFTPSelection.dragged(entry.id, current: browser.selection, ordered: ordered)
            let payload = SFTPDragPayload(side: pane.side, paths: paths)
            return NSItemProvider(object: payload.encoded as NSString)
        }
        .modifier(SFTPFolderDrop(enabled: entry.isNavigable, targeted: $dropTargeted) { paths, source in
            workspace.drop(paths: paths, from: source, onto: pane.side, folder: entry.path)
        })
    }

    private var nameText: AttributedString {
        var text = AttributedString(entry.name)
        if let range = SFTPFilterText.match(browser.filterText, in: entry.name),
           let lower = AttributedString.Index(range.lowerBound, within: text),
           let upper = AttributedString.Index(range.upperBound, within: text) {
            text[lower ..< upper].foregroundColor = SFTPColors.match
        }
        return text
    }

    private var renameField: some View {
        TextField("", text: Bindable(pane).renameText)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(Palette.searchFill))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.accent))
            .focused($renameFocused)
            .onAppear { renameFocused = true }
            .onSubmit { Task { await pane.commitRename() } }
            .onExitCommand { pane.renamingID = nil }
            .onChange(of: renameFocused) { _, focused in
                if !focused, pane.renamingID == entry.id { Task { await pane.commitRename() } }
            }
    }

    private func cell(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).lineLimit(1).padding(.leading, 12)
    }
}

/// Folder rows accept drops into themselves.
private struct SFTPFolderDrop: ViewModifier {
    let enabled: Bool
    @Binding var targeted: Bool
    let perform: @MainActor ([String], SFTPSide?) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onDrop(of: SFTPDrop.types, isTargeted: $targeted) { providers in
                SFTPDrop.load(providers, perform: perform)
                return true
            }
        } else {
            content
        }
    }
}

/// Native right-click menu with the same items and availability as the in-window menus.
struct SFTPNativeMenu: View {
    let workspace: SFTPWorkspace
    let side: SFTPSide
    let context: SFTPMenus.Context
    let rowID: String?

    var body: some View {
        let pane = workspace.pane(side)
        var state = workspace.menuState(side)
        if let rowID, let browser = pane.browser {
            state.selectionCount = SFTPSelection.contextClick(rowID, current: browser.selection).count
        }
        return ForEach(SFTPMenus.items(context), id: \.self) { action in
            if action == .refresh { Divider() }
            Button(role: action == .delete ? .destructive : nil) {
                workspace.perform(action, on: side, rowID: rowID)
            } label: {
                Label(SFTPMenus.title(action, showHidden: state.showHidden), systemImage: SFTPMenuView.symbol(action))
            }
            .disabled(!SFTPMenus.isEnabled(action, state))
        }
    }
}

/// Reads dropped items: our pane payload (plain text) or Finder file URLs.
enum SFTPDrop {
    static let types: [UTType] = [.fileURL, .utf8PlainText, .plainText]

    static func load(_ providers: [NSItemProvider], perform: @escaping @MainActor ([String], SFTPSide?) -> Void) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { @Sendable url, _ in
                    guard let url, url.isFileURL else { return }
                    let path = url.path(percentEncoded: false)
                    Task { @MainActor in perform([path], nil) }
                }
            } else if provider.canLoadObject(ofClass: NSString.self) {
                _ = provider.loadObject(ofClass: NSString.self) { @Sendable object, _ in
                    guard let text = object as? NSString, let payload = SFTPDragPayload.decode(text as String) else { return }
                    Task { @MainActor in perform(payload.paths, payload.side) }
                }
            }
        }
    }
}
