import Foundation

/// Job execution: conflict resolution, single files and recursive directories.
extension TransferQueue {
    private struct FileCopy {
        var source: String
        var destination: String
        var node: TransferNode
        var relativePath: String
    }

    /// Where the item goes, and what is there that the user chose to overwrite.
    private struct Target {
        var path: String
        var existing: TransferNode?
    }

    private struct TreeItem {
        /// With the source's names.
        var relativePath: String
        /// With those at the destination.
        var target: String
        var node: TransferNode
        /// A merge would overwrite something here.
        var isTaken = false
    }

    func run(_ id: TransferID) async {
        guard let job = jobs[id] else { return }
        let request = job.progress.request
        let meter = job.meter
        defer { TransferTargets.shared.release(id) }
        do {
            let endpoints = try endpoints(for: request)
            let source = try await endpoints.sourceNode(request.sourcePath)
            guard source.kind != .other || source.hasNoType else {
                throw SFTPError.failure("\(job.progress.name) is not a file or a folder")
            }
            guard let target = try await chooseTarget(id, request: request, source: source, endpoints: endpoints) else {
                finish(id, state: .skipped)
                return
            }
            update(id) { $0.destinationPath = target.path }
            if source.kind == .directory {
                if let existing = target.existing, existing.kind != .directory {
                    try await replace(target.path, existing, endpoints: endpoints) { partial in
                        try await self.copyDirectory(id, from: request.sourcePath, to: partial, root: source, endpoints: endpoints)
                    }
                } else {
                    try await copyDirectory(id, from: request.sourcePath, to: target.path, root: source, endpoints: endpoints)
                }
            } else {
                update(id) {
                    $0.bytesTotal = Int64(clamping: source.size)
                    $0.filesTotal = 1
                }
                let name = RemotePath.lastComponent(target.path)
                let copy = FileCopy(source: request.sourcePath, destination: target.path, node: source, relativePath: name)
                try await copyFile(id, copy, over: target.existing, endpoints: endpoints)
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
    private func chooseTarget(
        _ id: TransferID, request: TransferRequest, source: TransferNode, endpoints: TransferEndpoints
    ) async throws -> Target? {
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
                return try await uniqueTarget(id, name, request: request, endpoints: endpoints)
            }
        }
        // Another transfer is writing it: a second copy, never a question about a file half there.
        guard TransferTargets.shared.claim(target, on: endpoints.destination, for: id) else {
            return try await uniqueTarget(id, name, request: request, endpoints: endpoints)
        }
        guard let existing = try await endpoints.destinationNode(target) else { return Target(path: target) }
        switch try await resolve(id, request: request, target: target, source: source, existing: existing, endpoints: endpoints) {
        case .skip:
            return nil
        case .cancel:
            throw CancellationError()
        case .keepBoth:
            return try await uniqueTarget(id, name, request: request, endpoints: endpoints)
        case .overwrite:
            return Target(path: target, existing: existing)
        }
    }

    /// The next free name, which no other running transfer has either.
    private func uniqueTarget(
        _ id: TransferID, _ name: String, request: TransferRequest, endpoints: TransferEndpoints
    ) async throws -> Target {
        let directory = request.destinationDirectory
        let unique = try await RemotePath.uniqueName(name) { candidate in
            let path = RemotePath.join(directory, candidate)
            guard TransferTargets.shared.claim(path, on: endpoints.destination, for: id) else { return true }
            return try await endpoints.destinationNode(path) != nil
        }
        return Target(path: RemotePath.join(directory, unique))
    }

    private func resolve( // swiftlint:disable:this function_parameter_count
        _ id: TransferID, request: TransferRequest, target: String, source: TransferNode, existing: TransferNode,
        endpoints: TransferEndpoints
    ) async throws -> ConflictResolution {
        let replacesOtherKind = (source.hasNoType ? .file : source.kind) != existing.kind
        if let known = knownResolution(replacesOtherKind: replacesOtherKind) { return known }
        // One question at a time, so that an answer for all reaches the ones that wait.
        let lock = "question \(ObjectIdentifier(self))"
        try await NamedLock.shared.acquire(lock)
        defer { NamedLock.shared.release(lock) }
        if let known = knownResolution(replacesOtherKind: replacesOtherKind) { return known }
        // Another kind of item always stays until the copy is complete.
        let keepsOld = if replacesOtherKind { true } else { try await endpoints.keepsOldFile(target, existing) }
        return try await ask(TransferConflict(
            transferID: id, direction: request.direction, name: RemotePath.lastComponent(target), destinationPath: target,
            sourceIsDirectory: source.kind == .directory, existingIsDirectory: existing.kind == .directory,
            sourceSize: source.size, existingSize: existing.size,
            sourceModified: source.modified, existingModified: existing.modified,
            replacesOtherKind: replacesOtherKind, stoppingLosesExisting: !keepsOld
        ))
    }

    /// Copies to a hidden name beside `path`, and only then lets the copy take the place of what is there.
    private func replace(
        _ path: String, _ existing: TransferNode, endpoints: TransferEndpoints, copyTo: (String) async throws -> Void
    ) async throws {
        let partial = TransferEndpoints.hiddenPath(beside: path, "part")
        do {
            try await copyTo(partial)
            try Task.checkCancellation()
            try await endpoints.swap(partial, into: path, replacing: existing.kind)
        } catch {
            await endpoints.removeQuietly(partial)
            throw error
        }
    }

    private func copyFile(
        _ id: TransferID, _ copy: FileCopy, over existing: TransferNode?, endpoints: TransferEndpoints
    ) async throws {
        try Task.checkCancellation()
        guard let existing else { return try await writeFile(id, copy, isNew: true, endpoints: endpoints) }
        if case .local = endpoints.source, case .local = endpoints.destination, existing.kind == .file {
            try await endpoints.refuseSameFile(copy.source, copy.destination)
        }
        var beside = copy
        guard existing.kind == .file else {
            return try await replace(copy.destination, existing, endpoints: endpoints) { partial in
                beside.destination = partial
                try await writeFile(id, beside, endpoints: endpoints)
            }
        }
        guard let partial = try await endpoints.makeReplacement(for: copy.destination, source: copy.node) else {
            return try await writeOver(id, copy, endpoints: endpoints)
        }
        do {
            beside.destination = partial
            try await writeFile(id, beside, endpoints: endpoints)
            try Task.checkCancellation()
            try await endpoints.moveOver(partial, copy.destination)
        } catch {
            await endpoints.removeQuietly(partial)
            throw error
        }
    }

    /// Writes over the file itself, alone: what two transfers write to one file at a time is neither.
    private func writeOver(_ id: TransferID, _ copy: FileCopy, endpoints: TransferEndpoints) async throws {
        let lock = await endpoints.lockName(of: copy.destination)
        try await NamedLock.shared.acquire(lock)
        defer { NamedLock.shared.release(lock) }
        try await endpoints.refuseSameFile(copy.source, copy.destination)
        try await writeFile(id, copy, endpoints: endpoints)
    }

    private func writeFile(_ id: TransferID, _ copy: FileCopy, isNew: Bool = false, endpoints: TransferEndpoints) async throws {
        let (source, destination, node, relativePath) = (copy.source, copy.destination, copy.node, copy.relativePath)
        try Task.checkCancellation()
        guard let meter = jobs[id]?.meter else { return }
        let interval = options.progressInterval
        update(id) { $0.currentFile = relativePath }
        // Until it is open nothing was written, and what is there must stay.
        let onOpen: @Sendable () -> Void = { meter.partialPath = destination }
        try await endpoints.copyFile(
            from: source, to: destination, isNew: isNew, node: node, tuning: options.tuning, onOpen: onOpen
        ) { bytes in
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
        let rule: @Sendable () async throws -> NameRule = { try await endpoints.nameRule(in: RemotePath.parent(destination)) }
        var items = try await scanTree(source, endpoints: endpoints, rule: rule)
        let files = items.filter { $0.node.kind == .file }
        update(id) {
            $0.filesTotal = files.count
            // The server says how large they are, and may say anything.
            $0.bytesTotal = files.reduce(0) { min($0, .max / 2) + min(Int64(clamping: $1.node.size), .max / 2) }
            $0.renamed = items.filter { RemotePath.lastComponent($0.target).utf8.elementsEqual(RemotePath.lastComponent($0.relativePath).utf8) == false }
                .map { RenamedItem(path: $0.relativePath, name: RemotePath.lastComponent($0.target)) }
        }
        if try await endpoints.destinationNode(destination) != nil {
            try await findTaken(&items, in: destination, endpoints: endpoints)
        }
        try await endpoints.makeDestinationDirectory(destination, mode: root.mode | 0o700)
        var directories: [TreeItem] = [TreeItem(relativePath: "", target: "", node: root)]
        var skippedSymlinks: [String] = []
        var skippedOthers: [String] = []
        defer {
            update(id) {
                $0.skippedSymlinks = skippedSymlinks
                $0.skippedOthers = skippedOthers
            }
        }
        for item in items {
            try Task.checkCancellation()
            let from = RemotePath.join(source, item.relativePath)
            let to = RemotePath.join(destination, item.target)
            switch item.node.kind {
            case .directory:
                // Owner rwx while copying, so a read-only source directory can be filled.
                try await endpoints.makeDestinationDirectory(to, mode: item.node.mode | 0o700)
                directories.append(item)
            case .file:
                let copy = FileCopy(source: from, destination: to, node: item.node, relativePath: item.relativePath)
                // Looked at again: the copy may have taken long to get here.
                let existing = item.isTaken ? try await replaceableNode(to, endpoints: endpoints) : nil
                try await copyFile(id, copy, over: existing, endpoints: endpoints)
            case .symlink:
                skippedSymlinks.append(item.relativePath) // not followed inside trees (no loops)
            case .other:
                skippedOthers.append(item.relativePath) // devices, sockets and pipes are never copied
            }
        }
        // Deepest first, so setting a parent's mtime is not undone by writing into it.
        for directory in directories.reversed() {
            try? await endpoints.applyAttributes(
                directory.target.isEmpty ? destination : RemotePath.join(destination, directory.target),
                from: directory.node,
                permissions: options.preservePermissions, times: options.preserveModificationTime
            )
        }
        update(id) { $0.currentFile = nil }
    }

    /// Marks what a merge would overwrite. Fails before anything is written when that is not a file.
    private func findTaken(_ items: inout [TreeItem], in destination: String, endpoints: TransferEndpoints) async throws {
        let files = items.indices.filter { items[$0].node.kind == .file }
        let targets = files.map { RemotePath.join(destination, items[$0].target) }
        let taken = try await concurrently(targets) { try await self.replaceableNode($0, endpoints: endpoints) != nil }
        for (index, isTaken) in zip(files, taken) { items[index].isTaken = isTaken }
    }

    /// The file or link that a file may take the place of in a merge.
    private nonisolated func replaceableNode(_ path: String, endpoints: TransferEndpoints) async throws -> TransferNode? {
        guard let node = try await endpoints.destinationNode(path) else { return nil }
        guard node.kind == .file || node.kind == .symlink else { throw SFTPError.destinationExists(path) }
        return node
    }

    /// Pre-order walk of a source directory: each directory comes before its contents. Items the
    /// destination would take for one get names it can tell apart.
    private func scanTree(
        _ root: String, endpoints: TransferEndpoints, rule: @escaping @Sendable () async throws -> NameRule
    ) async throws -> [TreeItem] {
        var result: [TreeItem] = []
        var stack = [(path: "", target: "")]
        while let folder = stack.popLast() {
            try Task.checkCancellation()
            let children = try await endpoints.sourceChildren(RemotePath.join(root, folder.path)).sorted { $0.name < $1.name }
            let copied = children.filter { $0.node.kind == .file || $0.node.kind == .directory }
            var names = try await NameRule.distinct(copied.map(\.name), rule: rule)[...]
            var subdirectories: [(path: String, target: String)] = []
            for (name, node) in children {
                let isCopied = node.kind == .file || node.kind == .directory
                let item = TreeItem(
                    relativePath: RemotePath.join(folder.path, name),
                    target: RemotePath.join(folder.target, isCopied ? names.popFirst() ?? name : name), node: node
                )
                result.append(item)
                if node.kind == .directory { subdirectories.append((item.relativePath, item.target)) }
            }
            stack.append(contentsOf: subdirectories.reversed())
        }
        return result
    }
}
