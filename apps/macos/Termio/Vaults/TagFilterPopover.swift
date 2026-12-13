import SwiftUI
import TermioCore

/// Tag filter: search, one radio row per tag (hover shows rename and delete), Clear selection.
/// With no tags it explains how to add one.
struct TagFilterPopover: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var editing: String?
    @State private var editText = ""

    var body: some View {
        let tags = model.snapshot.tags.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
        if model.snapshot.tags.isEmpty {
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: "tag.fill", fill: Palette.selected, size: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Add tags").font(Typo.bodySemibold).foregroundStyle(.white)
                    Text("Tags help you filter hosts. Add one when editing a host.")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .popoverSurface(width: 285)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.textSecondary)
                    TextField("", text: $query, prompt: Text("Search tags").foregroundStyle(Palette.textPlaceholder))
                        .textFieldStyle(.plain)
                        .foregroundStyle(.white)
                }
                .font(Typo.body)
                .padding(.horizontal, 10)
                .frame(height: 34)
                ForEach(tags, id: \.self) { tag in
                    if editing == tag {
                        TextField("", text: $editText)
                            .textFieldStyle(.plain)
                            .font(Typo.body)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.accent))
                            .onSubmit { commitRename(tag) }
                            .onExitCommand { editing = nil }
                    } else {
                        TagRow(tag: tag, isSelected: model.tagFilter == tag) {
                            model.tagFilter = model.tagFilter == tag ? nil : tag
                        } onRename: {
                            editText = tag
                            editing = tag
                        } onDelete: {
                            model.requestDeleteTag(tag)
                        }
                    }
                }
                Rectangle().fill(Palette.divider).frame(height: 1).padding(.vertical, 4)
                MenuRow(symbol: nil, title: "Clear selection", isDisabled: model.tagFilter == nil) {
                    model.tagFilter = nil
                }
            }
            .popoverSurface(width: 220)
        }
    }

    private func commitRename(_ tag: String) {
        let name = editText
        editing = nil
        Task {
            await model.store.renameTag(tag, to: name)
            if model.tagFilter == tag { model.tagFilter = name.trimmingCharacters(in: .whitespaces) }
        }
    }
}

private struct TagRow: View {
    let tag: String
    let isSelected: Bool
    let onSelect: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(isSelected ? Palette.accent : Palette.textSecondary)
            Text(tag).font(Typo.body).foregroundStyle(.white).lineLimit(1)
            Spacer(minLength: 4)
            if hovering {
                IconButton(symbol: "pencil", size: 22, symbolSize: 11, help: "Rename", action: onRename)
                IconButton(symbol: "trash", size: 22, symbolSize: 11, help: "Delete", action: onDelete)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: Radius.control).fill(hovering ? Palette.hover : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
    }
}
