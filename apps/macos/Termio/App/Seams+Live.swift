import SwiftUI
import TermioCore

extension Seams {
    /// The real implementations: SSH sessions, key forms, SFTP.
    @MainActor static func live(services: AppServices, sessions: SessionManager) -> Seams {
        Seams(
            sessionContent: sessions,
            connector: sessions,
            sftpContent: SFTPContent(services: services),
            keyForms: KeyForms(services: services)
        )
    }
}
