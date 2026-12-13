#if DEBUG
import AppKit
import Foundation

/// Drag and drop without synthetic mouse events: builds the same `NSItemProvider`s that Finder
/// (file URL) and a pane row (`SFTPDragPayload` text) put on the pasteboard, and hands them to
/// the drop handler the panes use (`SFTPDrop.load` → `SFTPWorkspace.drop`).
///
///     sftpdrop finder <left|right> <local path>          a Finder file dropped on a pane
///     sftpdrop pane <left|right> <name> [folder]         a row dragged to the other pane
///                                                        (optionally onto a folder row there)
///     sftpdrop cd <left|right> <path>                     open a folder in that pane
///     sftpdrop connect <left|right> <host label>         connect that pane (both panes can be remote)
extension DebugChannelNSView {
    func runSFTPDrop(_ verb: String, _ arg: String, model: AppModel) -> Bool {
        guard verb == "sftpdrop" else { return false }
        guard let workspace = (model.seams.sftpContent as? SFTPContent)?.workspace else { return true }
        let words = arg.split(separator: " ").map(String.init)
        guard words.count >= 3, let side = SFTPSide(rawValue: words[1]) else {
            log.error("sftpdrop: bad arguments")
            return true
        }
        switch words[0] {
        case "cd":
            let path = words.dropFirst(2).joined(separator: " ")
            if let browser = workspace.pane(side).browser { Task { _ = await browser.navigate(to: path) } }
        case "connect":
            let label = words.dropFirst(2).joined(separator: " ")
            if let host = model.snapshot.hosts.values.first(where: { $0.displayName == label }) { workspace.connect(side, to: host) }
        case "finder":
            let path = (words.dropFirst(2).joined(separator: " ") as NSString).expandingTildeInPath
            let provider = NSItemProvider(object: URL(fileURLWithPath: path) as NSURL)
            SFTPDrop.load([provider]) { workspace.drop(paths: $0, from: $1, onto: side) }
        case "pane":
            let source = workspace.pane(side)
            guard let entry = source.browser?.visibleEntries.first(where: { $0.name == words[2] }) else { return true }
            let target = workspace.pane(side.other)
            let folder = words.count > 3 ? target.browser?.visibleEntries.first(where: { $0.name == words[3] })?.path : nil
            let payload = SFTPDragPayload(side: side, paths: [entry.path])
            let provider = NSItemProvider(object: payload.encoded as NSString)
            SFTPDrop.load([provider]) { workspace.drop(paths: $0, from: $1, onto: side.other, folder: folder) }
        default:
            log.error("sftpdrop: unknown source \(words[0], privacy: .public)")
        }
        return true
    }
}
#endif
