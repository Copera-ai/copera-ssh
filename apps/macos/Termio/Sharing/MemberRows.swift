import APIKit
import SwiftUI
import SyncKit

/// One access principal (person or team) with its role and Remove. `editable` is false for
/// people who cannot change it (not a manager, or a manager entry and I am not the owner).
struct AccessEntryRow: View {
    let entry: APIAccessEntry
    var editable: Bool
    /// Roles offered in the menu (Manager only for the owner).
    var roles: [APIRole]
    var lockedHelp: String?
    var onRole: (APIRole) -> Void
    var onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: isTeam ? "person.3.fill" : "person.fill", fill: isTeam ? Palette.tileGroup : Palette.tileHost, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(Typo.cardTitle).foregroundStyle(.white).lineLimit(1)
                Text(subtitle).font(Typo.cardSubtitle).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            RoleMenu(role: entry.role, roles: roles, editable: editable, lockedHelp: lockedHelp, onChange: onRole)
                .frame(width: 104, alignment: .trailing)
            if editable {
                IconButton(symbol: "minus.circle", tint: Palette.dangerText, help: "Remove access", action: onRemove)
            } else {
                Color.clear.frame(width: 28, height: 28)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.card))
    }

    private var isTeam: Bool { entry.principalType == .team }

    private var subtitle: String {
        if isTeam { return "Team \u{00B7} \(SharingCopy.people(entry.memberCount ?? 0))" }
        return "Person"
    }
}

/// Role label, or a menu of roles when editable.
struct RoleMenu: View {
    let role: APIRole
    var roles: [APIRole]
    var editable: Bool
    var lockedHelp: String?
    var onChange: (APIRole) -> Void

    var body: some View {
        if editable {
            Menu {
                ForEach(roles, id: \.self) { option in
                    Button {
                        if option != role { onChange(option) }
                    } label: {
                        if option == role { Label(SharingCopy.role(option), systemImage: "checkmark") } else {
                            Text(SharingCopy.role(option))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(SharingCopy.role(role))
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                }
                .font(Typo.bodyMedium)
                .foregroundStyle(.white)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Change role")
        } else {
            Text(SharingCopy.role(role))
                .font(Typo.bodyMedium)
                .foregroundStyle(Palette.textSecondary)
                .help(lockedHelp ?? "")
        }
    }
}

/// One resulting member: name, role, state, where the access comes from, key badge and actions
/// (Verify…, Make owner…, Forget security key…).
struct MemberRow: View {
    let member: VaultMemberInfo
    var canVerify: Bool
    var canMakeOwner: Bool
    var onVerify: () -> Void
    var onMakeOwner: () -> Void
    var onForgetKey: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(member.role == .owner ? Palette.tileGroup : Palette.tileHost)
                .frame(width: 34, height: 34)
                .overlay {
                    Text(String(member.displayName.prefix(1)).uppercased())
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(member.displayName).font(Typo.cardTitle).foregroundStyle(.white).lineLimit(1)
                    if member.displayName != member.email {
                        Text(member.email).font(Typo.cardSubtitle).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    }
                }
                detail
            }
            Spacer(minLength: 8)
            badge
            actions.frame(width: 28)
        }
        .padding(.horizontal, 12)
        .frame(height: 54)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.card))
    }

    /// "Editor · Active · via Platform" (state coloured when something is wrong).
    private var detail: some View {
        HStack(spacing: 0) {
            Text("\(SharingCopy.role(member.role)) \u{00B7} ")
            Text(SharingCopy.state(member)).foregroundStyle(stateTint)
            if let via { Text(" \u{00B7} \(via)") }
        }
        .font(Typo.cardSubtitle)
        .foregroundStyle(Palette.textSecondary)
        .lineLimit(1)
    }

    private var stateTint: Color {
        switch member.keyStatus {
        case .keyChanged: return Palette.warning
        case .notSetUp: return Palette.textSecondary
        default: return member.state == .pending ? Palette.accentHover : Palette.textSecondary
        }
    }

    /// Where the membership comes from (teams by name, "added directly" for a person entry).
    private var via: String? {
        guard !member.sources.isEmpty else { return nil }
        let names = member.sources.map { $0.principalType == .team ? $0.name : "added directly" }
        return "via " + names.formatted(.list(type: .and))
    }

    /// Verified / Unverified / You; nothing for Not set up yet and Key changed (the state says so).
    @ViewBuilder private var badge: some View {
        if member.keyStatus != .notSetUp, member.keyStatus != .keyChanged {
            KeyStatusBadge(status: member.keyStatus, name: member.displayName)
        }
    }

    @ViewBuilder private var actions: some View {
        if canVerify || canMakeOwner || member.canForgetKey {
            Menu {
                if canVerify {
                    Button(member.keyStatus == .verified ? "Verify again\u{2026}" : "Verify\u{2026}", action: onVerify)
                }
                if canMakeOwner {
                    Button("Make owner\u{2026}", action: onMakeOwner)
                }
                if member.canForgetKey {
                    Divider()
                    Button("Forget security key\u{2026}", role: .destructive, action: onForgetKey)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Actions for \(member.displayName)")
        } else {
            Color.clear.frame(width: 28, height: 28)
        }
    }
}
