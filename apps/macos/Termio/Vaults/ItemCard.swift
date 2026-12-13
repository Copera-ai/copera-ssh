import SwiftUI

/// The 60 pt card used by every grid: icon tile, title, subtitle; hover lightens the fill and
/// shows a pencil; selection draws a 2 pt accent outline.
struct ItemCard: View {
    var symbol: String
    var tileFill: Color
    var title: String
    var subtitle: String?
    var subtitleColor: Color = Palette.textSecondary
    var isSelected = false
    var showsPencil = true
    var onEdit: (() -> Void)?
    var onTap: (() -> Void)?
    var onDoubleTap: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: symbol, fill: tileFill)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typo.cardTitle)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Typo.cardSubtitle)
                        .foregroundStyle(subtitleColor)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if showsPencil, hovering, let onEdit {
                IconButton(symbol: "pencil", size: 28, symbolSize: 14, help: "Edit", action: onEdit)
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, 12)
        .frame(height: Metrics.cardHeight)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .fill(hovering ? Palette.hover : Palette.card)
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Palette.accent, lineWidth: 2)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .onHover { hovering = $0 }
        .gesture(TapGesture(count: 2).onEnded { onDoubleTap?() })
        .simultaneousGesture(TapGesture(count: 1).onEnded { onTap?() })
    }
}

/// Responsive card grid: columns of at least 300 pt (3 in a 1280 pt window, 2 with the panel).
struct CardGrid<Item: Identifiable, Card: View>: View {
    let items: [Item]
    var singleColumn = false
    let width: CGFloat
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        let count = singleColumn ? 1 : max(1, Int((width + Metrics.gridGapX) / (300 + Metrics.gridGapX)))
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Metrics.gridGapX), count: count),
            spacing: Metrics.gridGapY
        ) {
            ForEach(items) { card($0) }
        }
    }
}
