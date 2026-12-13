import Foundation

/// Job execution: conflict resolution, single files and recursive directories.
extension TransferQueue {
    private struct FileCopy {
        var source: String
        var destination: String
        var node: TransferNode
        var relativePath: String
    }

    private struct TreeItem {
        var relativePath: String
        var node: TransferNode
    }

    func run(_ id: TransferID) async {
        guard let job = jobs[id] else { return }
        let request = job.progress.request
        let meter = job.meter
        do {
            let endpoints = try endpoints(for: request)
            let source = try await endpoints.sourceNode(request.sourcePath)
            guard let destination = try await destinationPath(id, request: request, source: source, endpoints: endpoints) else {
                finish(id, state: .skipped)
                return
            }
            update(id) { $0.destinationPath = destination }
            if source.kind == .directory {
                try await copyDirectory(id, from: request.sourcePath, to: destination, root: source, endpoints: endpoints)
            } else {
                update(id) {
                    $0.bytesTotal = Int64(source.size)
                    $0.filesTotal = 1
                }
                let name = RemotePath.lastComponent(destination)
                let copy = FileCopy(source: request.sourcePath, destination: destination, node: source, relativePath: name)
                try await copyFile(id, copy, endpoints: endpoints)
            }
            finish(id, state: .completed)
        } catch {
            if options.partialFilePolicy == .remove, let partial = meter.partialPath,
               let endpoints = try? endpoints(for: request) {
                await endpoints.removePartial(partial)
            }
            meter.partialPath = nil
            finish(id, state: Self.finalState(for: error))
        }
    }

    /// Explicit locations win; otherwise "this Mac" or the queue's client, from the direction.
    func endpoints(for request: TransferRequest) throws -> TransferEndpoints {
        func side(_ explicit: TransferLocation?, remote: Bool) throws -> TransferLocation {
            if let explicit { return explicit }
            guard remote else { return .local }
            guard let client else { throw SFTPError.unsupported("this transfer queue has no SFTP session") }
            return .remote(client)
        }
        let direction = request.direction
        return TransferEndpoints(
            source: try side(request.source, remote: direction == .download || direction == .remoteCopy),
            destination: try side(request.destination, remote: direction == .upload || direction == .remoteCopy)
        )
    }

    static func finalState(for error: any Error) -> TransferState {
        switch error {
        case is CancellationError: .cancelled
        case let error as SFTPError: .failed(error)
        default: .failed(.badMessage(String(describing: error)))
        }
    }

    /// Where the item goes after conflict resolution; nil = skip. Throws CancellationError for "cancel".
    private func destinationPath(
        _ id: TransferID, request: TransferRequest, source: TransferNode, endpoints: TransferEndpoints
    ) async throws -> String? {
        let name = RemotePath.lastComponent(request.sourcePath)
        let target = RemotePath.join(request.destinationDirectory, name)
        if endpoints.source == endpoints.destination {
            let source = RemotePath.normalize(request.sourcePath)
            let directory = RemotePath.normalize(request.destinationDirectory)
            if directory == source || directory.hasPrefix(source + "/") {
                throw SFTPError.failure("\(name) cannot be copied into itself")
            }
            if RemotePath.normalize(target) == source {
                // Copying an item next to itself duplicates it (Finder style) instead of truncating it.
                let unique = try await RemotePath.uniqueName(name) { candidate in
                    try await endpoints.destinationNode(RemotePath.join(directory, candidate)) != nil
                }
                return RemotePath.join(request.destinationDirectory, unique)
            }
        }
        guard let existing = try await endpoints.destinationNode(target) else { return target }
        guard hasConflictHandler || stickyResolution != nil else { throw SFTPError.destinationExists(target) }
        let conflict = TransferConflict(
            transferID: id, direction: request.direction, name: name, destinationPath: target,
            sourceIsDirectory: source.kind == .directory, existingIsDirectory: existing.kind == .directory,
            sourceSize: source.size, existingSize: existing.size,
            sourceModified: source.modified, existingModified: existing.modified
        )
        switch await resolve(conflict) {
        case .skip:
            return nil
        case .cancel:
            throw CancellationError()
        case .keepBoth:
            let directory = request.destinationDirectory
            let unique = try await RemotePath.uniqueName(name) { candidate in
                try await endpoints.destinationNode(RemotePath.join(directory, candidate)) != nil
            }
            return RemotePath.join(directory, unique)
        case .overwrite:
            // A directory merges into a directory; anything else is replaced. A symlink is removed
            // first so the write never goes through it.
            let merges = source.kind == .directory && existing.kind == .directory
            if !merges, existing.kind != source.kind || existing.kind == .symlink {
                try await endpoints.removeDestination(target, kind: existing.kind)
            }
            return target
        }
    }

    private func copyFile(_ id: TransferID, _ copy: FileCopy, endpoints: TransferEndpoints) async throws {
        let (source, destination, node, relativePath) = (copy.source, copy.destination, copy.node, copy.relativePath)
        try Task.checkCancellation()
        guard let meter = jobs[id]?.meter else { return }
        let interval = options.progressInterval
        meter.partialPath = destination
        update(id) { $0.currentFile = relativePath }
        try await endpoints.copyFile(from: source, to: destination, node: node, tuning: options.tuning) { bytes in
            if meter.record(currentFileBytes: bytes, interval: interval) {
                Task { await self.emitProgress(id) }
            }
        }
        meter.partialPath = nil
        meter.completeFile()
        // Attributes are best effort: a server may refuse utimes/chmod on some file systems.
        try? await endpoints.applyAttributes(
            destination, from: node,
            permissions: options.preservePermissions, times: options.preserveModificationTime
        )
        emitProgress(id)
        update(id) { $0.filesDone += 1 }
    }

    private func copyDirectory(
        _ id: TransferID, from source: String, to destination: String, root: TransferNode, endpoints: TransferEndpoints
    ) async throws {
        let items = try await scanTree(source, endpoints: endpoints)
        let files = items.filter { $0.node.kind == .file }
        update(id) {
            $0.filesTotal = files.count
            $0.bytesTotal = files.reduce(0) { $0 + Int64($1.node.size) }
        }
        try await endpoints.makeDestinationDirectory(destination, mode: root.mode | 0o700)
        var directories: [TreeItem] = [TreeItem(relativePath: "", node: root)]
        var skippedSymlinks: [String] = []
        defer { update(id) { $0.skippedSymlinks = skippedSymlinks } }
        for item in items {
            try Task.checkCancellation()
            let from = RemotePath.join(source, item.relativePath)
            let to = RemotePath.join(destination, item.relativePath)
            switch item.node.kind {
            case .directory:
                // Owner rwx while copying, so a read-only source directory can be filled.
                try await endpoints.makeDestinationDirectory(to, mode: item.node.mode | 0o700)
                directories.append(item)
            case .file:
                let copy = FileCopy(source: from, destination: to, node: item.node, relativePath: item.relativePath)
                try await copyFile(id, copy, endpoints: endpoints)
            case .symlink:
                skippedSymlinks.append(item.relativePath) // not followed inside trees (no loops)
            case .other:
                continue // devices, sockets and pipes are never copied
            }
        }
        // Deepest first, so setting a parent's mtime is not undone by writing into it.
        for directory in directories.reversed() {
            try? await endpoints.applyAttributes(
                directory.relativePath.isEmpty ? destination : RemotePath.join(destination, directory.relativePath),
                from: directory.node,
                permissions: options.preservePermissions, times: options.preserveModificationTime
            )
        }
        update(id) { $0.currentFile = nil }
    }

    /// Pre-order walk of a source directory: each directory comes before its contents.
    private func scanTree(_ root: String, endpoints: TransferEndpoints) async throws -> [TreeItem] {
        var result: [TreeItem] = []
        var stack: [String] = [""]
        while let relative = stack.popLast() {
            try Task.checkCancellation()
            let children = try await endpoints.sourceChildren(RemotePath.join(root, relative))
                .sorted { $0.name < $1.name }
            var subdirectories: [String] = []
            for child in children {
                let path = relative.isEmpty ? child.name : relative + "/" + child.name
                result.append(TreeItem(relativePath: path, node: child.node))
                if child.node.kind == .directory { subdirectories.append(path) }
            }
            stack.append(contentsOf: subdirectories.reversed())
        }
        return result
    }
}
