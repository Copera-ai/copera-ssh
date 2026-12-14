import APIKit
import SwiftUI
import SyncKit
import TermioCore

/// "Add people or teams…": search the workspace directory, choose a role, add. People and teams
/// are paged separately ("Load more"). Done goes back to Members.
struct AccessPickerSheet: View {
    let account: AccountModel
    let vault: VaultID
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var role: APIRole = .editor
    @State private var adding: String?
    @FocusState private var searchFocused: Bool

    private var isOwner: Bool { account.isOwner(of: vault) }
    private var results: DirectoryResults { account.directory }
    private var entries: [APIAccessEntry] { account.access[vault] ?? [] }

    var body: some View {
        SharingModalCard(title: "Add people or teams to \(account.vaultName(vault))", width: 600, onClose: back) {
            controls
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    peopleSection
                    teamsSection
                }
            }
            .frame(height: 330)
            SharingErrorText(account: account)
        } footer: {
            Spacer()
            Button("Done", action: back)
                .buttonStyle(AppButtonStyle(kind: .primary))
                .keyboardShortcut(.cancelAction)
        }
        .task(id: query) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            await account.searchDirectory(query)
        }
        .onAppear { searchFocused = true }
    }

    // MARK: Search and role

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Metrics.fieldGap) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.textSecondary)
                    TextField("", text: $query, prompt: Text("Search people and teams").foregroundStyle(Palette.textPlaceholder))
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                    if results.loading { ProgressView().controlSize(.small) }
                }
                .font(Typo.body)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: Metrics.controlHeight)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.inputBorder))
                Picker("", selection: $role) {
                    if isOwner { Text(SharingCopy.role(.manager)).tag(APIRole.manager) }
                    Text(SharingCopy.role(.editor)).tag(APIRole.editor)
                    Text(SharingCopy.role(.viewer)).tag(APIRole.viewer)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 120)
                .help("Role for the people and teams you add")
            }
            Text("Add as \(SharingCopy.role(role).lowercased()): \(SharingCopy.roleHint(role).lowercased()).")
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
        }
    }

    // MARK: Results

    @ViewBuilder private var peopleSection: some View {
        sectionTitle("People")
        if results.people.isEmpty { emptyLine("No people found.") }
        ForEach(results.people, id: \.userId) { person in
            row(Candidate(
                id: "user:\(person.userId)", letter: person.name.prefix(1).uppercased(), symbol: nil,
                title: person.name.isEmpty ? person.email : person.name,
                subtitle: person.hasKeys ? person.email : "\(person.email) \u{00B7} Not set up yet",
                status: status(ofUser: person.userId)
            )) {
                await account.addAccess(.user, id: person.userId, role: role, to: vault)
            }
        }
        if results.peopleCursor != nil { loadMore { await account.loadMorePeople() } }
    }

    @ViewBuilder private var teamsSection: some View {
        sectionTitle("Teams").padding(.top, 10)
        if results.teams.isEmpty { emptyLine("No teams found.") }
        ForEach(results.teams, id: \.teamId) { team in
            row(Candidate(
                id: "team:\(team.teamId)", letter: nil, symbol: "person.3.fill", title: team.name,
                subtitle: "Team \u{00B7} \(SharingCopy.people(team.memberCount))",
                status: entries.first { $0.principalType == .team && $0.principalId == team.teamId }
                    .map { "Added as \(SharingCopy.role($0.role).lowercased())" }
            )) {
                await account.addAccess(.team, id: team.teamId, role: role, to: vault)
            }
        }
        if results.teamsCursor != nil { loadMore { await account.loadMoreTeams() } }
    }

    /// Why a person cannot be added again (owner, or already a direct entry).
    private func status(ofUser userId: String) -> String? {
        if account.vaultInfo[vault]?.ownerId == userId || account.members[vault]?.contains(where: { $0.userId == userId && $0.role == .owner }) == true {
            return "Owner"
        }
        return entries.first { $0.principalType == .user && $0.principalId == userId }
            .map { "Added as \(SharingCopy.role($0.role).lowercased())" }
    }

    /// One directory result as a row.
    private struct Candidate {
        var id: String
        var letter: String?
        var symbol: String?
        var title: String
        var subtitle: String
        /// Why it cannot be added (already has access, owner); nil = "Add".
        var status: String?
    }

    private func row(_ candidate: Candidate, add: @escaping @MainActor () async -> Void) -> some View {
        let id = candidate.id
        return HStack(spacing: 12) {
            if let symbol = candidate.symbol {
                IconTile(symbol: symbol, fill: Palette.tileGroup, size: 32)
            } else {
                Circle().fill(Palette.tileHost).frame(width: 32, height: 32).overlay {
                    Text(candidate.letter ?? "?").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.title).font(Typo.cardTitle).foregroundStyle(.white).lineLimit(1)
                Text(candidate.subtitle).font(Typo.cardSubtitle).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let status = candidate.status {
                Text(status).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            } else if adding == id {
                ProgressView().controlSize(.small).frame(width: 64)
            } else {
                Button("Add") {
                    adding = id
                    Task {
                        await add()
                        adding = nil
                    }
                }
                .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
                .disabled(adding != nil)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.card))
    }

    private func loadMore(_ action: @escaping @MainActor () async -> Void) -> some View {
        Button("Load more") { Task { await action() } }
            .buttonStyle(AppButtonStyle(kind: .ghost, height: Metrics.smallButtonHeight))
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(Typo.caption.weight(.semibold)).foregroundStyle(Palette.textSecondary)
    }

    @ViewBuilder
    private func emptyLine(_ text: String) -> some View {
        if results.loaded || !results.loading { SharingText(text).padding(.vertical, 4) }
    }

    private func back() {
        model.sharing.open(.members(vault), account: account)
    }
}
