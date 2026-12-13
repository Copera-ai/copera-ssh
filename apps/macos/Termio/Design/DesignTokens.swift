import SwiftUI

/// Every colour, size and type style of the app in one place (dark theme only in v1).
/// Values follow the layout reference measurements; see `docs/design.md` for the table.
enum Palette {
    // Background layers, darkest first.
    static let sessionShell = Color(hex: 0x141525)
    static let chrome = Color(hex: 0x141825)
    static let base = Color(hex: 0x1B1C2C)
    static let surface = Color(hex: 0x222635)
    static let card = Color(hex: 0x242535)
    static let hover = Color(hex: 0x2C2F40)
    static let selected = Color(hex: 0x36394B)
    static let searchFill = Color(hex: 0x36394D)
    static let secondaryButton = Color(hex: 0x343746)
    static let secondaryButtonOnShell = Color(hex: 0x26293A)
    static let tabActive = Color(hex: 0x272B38)
    static let tabInactive = Color(hex: 0x1F202D)
    static let popover = Color(hex: 0x222635)
    static let backdrop = Color.black.opacity(0.55)

    // Lines.
    static let inputBorder = Color(hex: 0x393C4B)
    static let divider = Color(hex: 0x2E2F3E)
    static let sectionDivider = Color(hex: 0x36394B)
    static let sidebarBorder = Color(hex: 0x282C3B)
    static let popoverBorder = Color.white.opacity(0.08)

    // Neutral fills.
    static let muted = Color(hex: 0x505367)
    static let chip = Color(hex: 0x505368)

    // Text.
    static let textPrimary = Color.white
    static let textSecondary = Color(hex: 0x898E9D)
    static let textGroupCount = Color(hex: 0xDDE1EC)
    static let textPlaceholder = Color(hex: 0x535668)
    static let textSearchPlaceholder = Color(hex: 0x8A8DA1)
    static let textDisabled = Color(hex: 0x575A6B)

    // Accent and status.
    static let accent = Color(hex: 0x1C86F6)
    static let accentHover = Color(hex: 0x59A3F9)
    static let link = Color(hex: 0x2790FF)
    static let success = Color(hex: 0x1CAC5C)
    static let successFill = Color(hex: 0x182E2E)
    static let danger = Color(hex: 0xE54457)
    static let dangerText = Color(hex: 0xF13760)
    static let warning = Color(hex: 0xF7A23B)

    // Entity tiles.
    static let tileHost = Color(hex: 0x0B4A72)
    static let tileGroup = Color(hex: 0x094468)
    static let tileKey = Color(hex: 0x0C4063)
    static let tileNeutral = Color(hex: 0x2A2D3D)
}

enum Metrics {
    static let windowWidth: CGFloat = 1280
    static let windowHeight: CGFloat = 800
    static let minWindowWidth: CGFloat = 960
    static let minWindowHeight: CGFloat = 560

    static let tabBarHeight: CGFloat = 50
    static let tabHeight: CGFloat = 30
    static let tabTop: CGFloat = 11
    static let tabGap: CGFloat = 6
    static let tabsLeading: CGFloat = 82
    static let homeTabActiveWidth: CGFloat = 139
    static let homeTabInactiveWidth: CGFloat = 80
    static let sessionTabActiveWidth: CGFloat = 240
    static let sessionTabInactiveWidth: CGFloat = 180
    static let trafficLightCenterY: CGFloat = 24
    static let trafficLightFirstCenterX: CGFloat = 18

    static let sidebarWidth: CGFloat = 184
    static let sidebarItemHeight: CGFloat = 36
    static let sidebarItemPitch: CGFloat = 44
    static let sidebarInset: CGFloat = 10

    static let headerStripHeight: CGFloat = 101
    static let toolbarOnlyHeight: CGFloat = 56
    static let searchHeight: CGFloat = 36
    static let contentPadding: CGFloat = 31
    static let gridGapX: CGFloat = 11
    static let gridGapY: CGFloat = 13

    static let cardHeight: CGFloat = 60
    static let tileSize: CGFloat = 40
    static let panelWidth: CGFloat = 340
    static let panelHeaderHeight: CGFloat = 58
    static let panelMargin: CGFloat = 16
    static let panelCardPadding: CGFloat = 20

    static let controlHeight: CGFloat = 36
    static let smallButtonHeight: CGFloat = 30
    static let fieldGap: CGFloat = 10
    static let menuRowHeight: CGFloat = 40
}

enum Radius {
    static let control: CGFloat = 8
    static let small: CGFloat = 6
    static let tile: CGFloat = 10
    static let card: CGFloat = 12
    static let popover: CGFloat = 10
    static let modal: CGFloat = 16
}

enum Typo {
    static let body = Font.system(size: 14)
    static let bodyMedium = Font.system(size: 14, weight: .medium)
    static let bodySemibold = Font.system(size: 14, weight: .semibold)
    static let cardTitle = Font.system(size: 14, weight: .medium)
    static let cardSubtitle = Font.system(size: 11.5)
    static let caption = Font.system(size: 12)
    static let sectionTitle = Font.system(size: 15, weight: .bold)
    static let panelTitle = Font.system(size: 15, weight: .bold)
    static let heading = Font.system(size: 18, weight: .bold)
    static let emptyTitle = Font.system(size: 17, weight: .semibold)
    static let modalTitle = Font.system(size: 17)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

extension Animation {
    static let panelSlide = Animation.easeOut(duration: 0.25)
    static let tabResize = Animation.easeOut(duration: 0.15)
    static let fade = Animation.easeInOut(duration: 0.18)
}
