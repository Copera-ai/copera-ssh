import Foundation
@testable import SFTPKit

extension FakeSFTPServer {
    func dispatch(_ type: UInt8, id: UInt32, reader: inout ByteReader) throws -> [UInt8]? {
        switch type {
        case FXP.open, FXP.close, FXP.read, FXP.write, FXP.fstat, FXP.fsetstat, FXP.opendir, FXP.readdir:
            try handleOp(type, id: id, reader: &reader)
        case FXP.extended:
            try extended(id: id, reader: &reader)
        default:
            try pathOp(type, id: id, reader: &reader)
        }
    }

    // MARK: path requests

    private func pathOp(_ type: UInt8, id: UInt32, reader: inout ByteReader) throws -> [UInt8] {
        let path = locate(try reader.string())
        try check(path)
        switch type {
        case FXP.realpath:
            let full = config.pathPrefix + path
            return reply(FXP.name, id) { $0.u32(1); $0.string(full); $0.string(full); $0.attrs(SFTPAttributes()) }
        case FXP.stat, FXP.lstat:
            return try statReply(path, id: id, follow: type == FXP.stat)
        case FXP.setstat:
            try setAttributes(path, try reader.attrs())
            return status(id, 0)
        case FXP.mkdir:
            let attrs = try reader.attrs()
            try mutate { nodes in
                guard nodes[path] == nil else { throw FakeError.status(4, "exists") }
                guard nodes[RemotePath.parent(path)]?.kind == .directory else { throw FakeError.status(2, "no parent") }
                nodes[path] = Node(kind: .directory, mode: FileMode.directory | ((attrs.permissions ?? 0o755) & 0o7777))
            }
            return status(id, 0)
        case FXP.remove, FXP.rmdir:
            if type == FXP.rmdir, let code = config.failRmdir[path] { throw FakeError.status(code, "") }
            try removeNode(path, directory: type == FXP.rmdir)
            return status(id, 0)
        case FXP.rename:
            try move(path, to: locate(try reader.string()), replace: false)
            return status(id, 0)
        case FXP.readlink:
            if node(path)?.isJunction == true { throw FakeError.status(config.readlinkOfJunction, "") }
            if node(path)?.kind == .directory { throw FakeError.status(config.readlinkOfFolder, "") }
            guard let target = node(path)?.target else { throw FakeError.status(2, "not a link") }
            return reply(FXP.name, id) { $0.u32(1); $0.string(target); $0.string(target); $0.attrs(SFTPAttributes()) }
        case FXP.symlink:
            let link = resolve(try reader.string())
            addSymlink(link, target: path)
            return status(id, 0)
        default:
            throw FakeError.status(8, "unsupported \(type)")
        }
    }

    private func statReply(_ path: String, id: UInt32, follow: Bool) throws -> [UInt8] {
        let found = state.withLock { state in
            state.nodes[follow ? followed(path, in: state.nodes) : path]
        }
        guard let found else { throw FakeError.status(2, "no such file") }
        return reply(FXP.attrs, id) { $0.attrs(attrs(of: found, at: path)) }
    }

    func mutate(_ body: (inout [String: Node]) throws -> Void) throws {
        try state.withLock { try body(&$0.nodes) }
    }

    /// Like a server whose user is not root: a file cannot be given to someone else.
    private func setAttributes(_ path: String, _ attrs: SFTPAttributes) throws {
        if attrs.mtime != nil, config.refusesTimes { throw FakeError.status(3, "times") }
        try mutate { nodes in
            guard var node = nodes[path] else { throw FakeError.status(2, "no such file") }
            if let uid = attrs.uid, uid != node.uid { throw FakeError.status(3, "owner") }
            if let perms = attrs.permissions { node.mode = (node.mode & FileMode.typeMask) | (perms & 0o7777) }
            if let mtime = attrs.mtime { node.mtime = mtime }
            if let size = attrs.size { node.data = Array(node.data.prefix(Int(size))) }
            nodes[path] = node
        }
        state.withLock { $0.stats.setstats.append(path) }
    }

    private func removeNode(_ path: String, directory: Bool) throws {
        try mutate { nodes in
            guard let node = nodes[path] else { throw FakeError.status(2, "no such file") }
            if directory {
                guard node.kind == .directory || node.isJunction else { throw FakeError.status(4, "not a directory") }
                guard !nodes.keys.contains(where: { $0.hasPrefix(path + "/") }) else { throw FakeError.status(4, "not empty") }
            } else if node.kind == .directory || node.isJunction {
                throw FakeError.status(4, "is a directory")
            }
            nodes[path] = nil
        }
    }

    private func move(_ from: String, to: String, replace: Bool) throws {
        try check(to)
        try mutate { nodes in
            guard nodes[from] != nil else { throw FakeError.status(2, "no such file") }
            if nodes[to] != nil, !replace { throw FakeError.status(4, "target exists") }
            for key in nodes.keys where key == from || key.hasPrefix(from + "/") {
                nodes[to + key.dropFirst(from.count)] = nodes.removeValue(forKey: key)
            }
        }
    }

    // MARK: handle requests

    private func handleOp(_ type: UInt8, id: UInt32, reader: inout ByteReader) throws -> [UInt8]? {
        if type == FXP.open { return try open(id: id, reader: &reader) }
        if type == FXP.opendir { return try openDirectory(id: id, path: locate(try reader.string())) }
        let key = String(bytes: try reader.bytes(), encoding: .utf8) ?? ""
        guard let handle = state.withLock({ $0.handles[key] }) else { throw FakeError.status(4, "bad handle") }
        switch (type, handle) {
        case (FXP.close, _):
            state.withLock { $0.handles[key] = nil }
            return status(id, 0)
        case let (FXP.read, .file(path)):
            return try readData(path, id: id, offset: try reader.u64(), length: Int(try reader.u32()))
        case let (FXP.write, .file(path)):
            return try writeData(path, id: id, offset: try reader.u64(), data: Array(try reader.bytes()))
        case let (FXP.fstat, .file(path)):
            return try statReply(path, id: id, follow: false)
        case let (FXP.fsetstat, .file(path)):
            try setAttributes(path, try reader.attrs())
            return status(id, 0)
        case let (FXP.readdir, .directory(names, cursor)):
            return readDirectory(key: key, id: id, names: names, cursor: cursor)
        default:
            throw FakeError.status(4, "wrong handle kind")
        }
    }

    private func newHandle(_ handle: Handle) -> String {
        state.withLock { state in
            let key = "h\(state.nextHandle)"
            state.nextHandle += 1
            state.handles[key] = handle
            return key
        }
    }

    private func open(id: UInt32, reader: inout ByteReader) throws -> [UInt8] {
        let path = locate(try reader.string())
        try check(path)
        let flags = SFTPOpenFlags(rawValue: try reader.u32())
        let attrs = try reader.attrs()
        try mutate { nodes in
            let target = followed(path, in: nodes)
            if var node = nodes[target] {
                if flags.contains(.write), node.mode & 0o200 == 0 { throw FakeError.status(3, "read only") }
                guard node.kind == .file else { throw FakeError.status(4, "not a file") }
                if flags.contains(.exclusive) { throw FakeError.status(4, "exists") }
                if flags.contains(.truncate) { node.data = [] }
                nodes[target] = node
            } else {
                guard flags.contains(.create) else { throw FakeError.status(2, "no such file") }
                guard nodes[RemotePath.parent(target)]?.kind == .directory else { throw FakeError.status(2, "no parent") }
                nodes[target] = Node(kind: .file, mode: FileMode.regular | ((attrs.permissions ?? 0o644) & 0o7777))
            }
        }
        let key = newHandle(.file(path))
        return reply(FXP.handle, id) { $0.string(key) }
    }

    private func openDirectory(id: UInt32, path: String) throws -> [UInt8] {
        try check(path)
        let names: [String]? = state.withLock { state in
            let target = followed(path, in: state.nodes)
            guard state.nodes[target]?.kind == .directory else { return nil }
            let prefix = target == "/" ? "/" : target + "/"
            let children = state.nodes.keys.filter { $0.hasPrefix(prefix) && $0 != target && !$0.dropFirst(prefix.count).contains("/") }
            return [".", ".."] + children.map { String($0.dropFirst(prefix.count)) }.sorted()
        }
        guard let names else { throw FakeError.status(2, "not a directory") }
        let key = newHandle(.directory(names: (names + config.extraNames).map { RemotePath.join(path, $0) }, cursor: 0))
        return reply(FXP.handle, id) { $0.string(key) }
    }

    /// Two names per batch, so listings always take several READDIRs.
    private func readDirectory(key: String, id: UInt32, names: [String], cursor: Int) -> [UInt8] {
        guard cursor < names.count else { return status(id, 1, "EOF") }
        let batch = Array(names[cursor ..< min(cursor + 2, names.count)])
        state.withLock { $0.handles[key] = .directory(names: names, cursor: cursor + batch.count) }
        let nodes = state.withLock { $0.nodes }
        return reply(FXP.name, id) { writer in
            writer.u32(UInt32(batch.count))
            for path in batch {
                let name = config.extraNames.first { path.hasSuffix("/" + $0) } ?? RemotePath.lastComponent(path)
                let node = nodes[locate(path)] ?? Node(kind: .directory, mode: 0o040755)
                writer.string(name.hasSuffix("/") ? "." : name)
                writer.string("\(FileMode.symbolic(node.mode)) 1 test test \(node.data.count) Jan 1 00:00 \(name)")
                writer.attrs(attrs(of: node, at: path, listed: true))
            }
        }
    }

    private func readData(_ path: String, id: UInt32, offset: UInt64, length: Int) throws -> [UInt8] {
        if let stall = config.stallReadsFrom, offset >= stall { throw FakeError.stall }
        guard let data = node(followed(path, in: state.withLock { $0.nodes }))?.data else { throw FakeError.status(2, "gone") }
        guard offset < UInt64(data.count) else { return status(id, 1, "EOF") }
        let limit = min(length, config.maxReadReply ?? length)
        let slice = data[Int(offset) ..< min(data.count, Int(offset) + limit)]
        return reply(FXP.data, id) { $0.string(slice) }
    }

    private func writeData(_ path: String, id: UInt32, offset: UInt64, data: [UInt8]) throws -> [UInt8] {
        if let stall = config.stallWritesFrom, offset >= stall { throw FakeError.stall }
        try mutate { nodes in
            let target = followed(path, in: nodes)
            guard var node = nodes[target] else { throw FakeError.status(2, "gone") }
            let end = Int(offset) + data.count
            if node.data.count < end { node.data += [UInt8](repeating: 0, count: end - node.data.count) }
            node.data.replaceSubrange(Int(offset) ..< end, with: data)
            nodes[target] = node
        }
        let reply = status(id, 0)
        if let gate = config.gateWritesFrom, offset >= gate {
            if !state.withLock(\.gateOpen) {
                gatedReplies.withLock { $0.append(reply) }
                throw FakeError.stall
            }
        }
        return reply
    }

    // MARK: extensions

    private func extended(id: UInt32, reader: inout ByteReader) throws -> [UInt8] {
        let name = try reader.string()
        guard config.extensions.contains(where: { $0.0 == name }) else { throw FakeError.status(8, "unsupported") }
        switch name {
        case "limits@openssh.com":
            let limits = config.limits
            return reply(FXP.extendedReply, id) {
                $0.u64(limits.maxPacket); $0.u64(limits.maxRead); $0.u64(limits.maxWrite); $0.u64(limits.maxOpenHandles)
            }
        case "posix-rename@openssh.com":
            try move(locate(try reader.string()), to: locate(try reader.string()), replace: true)
            return status(id, 0)
        case "statvfs@openssh.com":
            return reply(FXP.extendedReply, id) { writer in
                for value: UInt64 in [4096, 4096, 1000, 500, 400, 100, 50, 50, 1, 0, 255] { writer.u64(value) }
            }
        case "home-directory":
            let home = home
            return reply(FXP.name, id) { $0.u32(1); $0.string(home); $0.string(home); $0.attrs(SFTPAttributes()) }
        case "fsync@openssh.com":
            state.withLock { $0.stats.fsyncs += 1 }
            return status(id, 0)
        default:
            throw FakeError.status(8, "unsupported")
        }
    }
}
