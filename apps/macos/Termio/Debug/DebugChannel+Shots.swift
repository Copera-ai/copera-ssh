#if DEBUG
import AppKit

import SFTPKit

/// README screenshots: `window <width> <height>` resizes the main window (points) and centres it;
/// `conflict overwrite|skip|keepBoth` answers the transfer conflict prompt.
extension DebugChannelNSView {
    func runShots(_ verb: String, _ arg: String, model: AppModel) -> Bool {
        if verb == "conflict" {
            if let resolution = ConflictResolution(rawValue: arg) {
                (model.seams.sftpContent as? SFTPContent)?.workspace.transfers.answer(resolution, applyToAll: false)
            }
            return true
        }
        guard verb == "window" else { return false }
        let size = arg.split(separator: " ").compactMap { Double($0) }
        guard size.count == 2, let window else { return true }
        window.setContentSize(NSSize(width: size[0], height: size[1]))
        window.center()
        return true
    }
}
#endif
