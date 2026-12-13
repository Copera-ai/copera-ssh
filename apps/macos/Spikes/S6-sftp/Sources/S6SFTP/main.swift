import CryptoKit
import Darwin
import Foundation
import Synchronization

// Usage: S6SFTP <command> [args...] -- <ssh args ending in: -s user@host sftp>
//   functional <localScratchDir>
//   upload <local> <remote> <window> <chunk>
//   download <remote> <local> <window> <chunk> [<hookAfterBytes> <hookShellCmd>]
//   probe
//   cleanup <remoteFile> <remoteDir>

signal(SIGPIPE, SIG_IGN)

let argv = Array(CommandLine.arguments.dropFirst())
guard let dash = argv.firstIndex(of: "--"), dash >= 1 else {
    FileHandle.standardError.write(Data("usage: S6SFTP <command> [args] -- <ssh args>\n".utf8))
    exit(2)
}
let command = argv[0]
let cmdArgs = Array(argv[1 ..< dash])
let sshArgs = Array(argv[(dash + 1)...])

@Sendable func log(_ s: String) { print(s); fflush(stdout) }

func sha256(file: String) throws -> String {
    let h = try FileHandle(forReadingFrom: URL(fileURLWithPath: file))
    defer { try? h.close() }
    var hasher = SHA256()
    while let d = try h.read(upToCount: 4 << 20), !d.isEmpty { hasher.update(data: d) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

func check(_ ok: Bool, _ what: String) throws {
    log("\(ok ? "ok  " : "FAIL") \(what)")
    if !ok { throw SFTPError.badMessage("check failed: \(what)") }
}

func expectStatus(_ code: UInt32, _ what: String, _ body: () async throws -> Void) async throws {
    do {
        try await body()
        try check(false, "\(what) should fail with \(SFTPError.statusName(code))")
    } catch let SFTPError.status(c, msg) {
        try check(c == code, "\(what) -> \(SFTPError.statusName(c)) \"\(msg)\"")
    }
}

@Sendable func runShell(_ cmd: String) -> Int32 {
    var pid: pid_t = 0
    let args: [UnsafeMutablePointer<CChar>?] = ["/bin/sh", "-c", cmd].map { strdup($0) } + [nil]
    defer { args.forEach { free($0) } }
    guard posix_spawn(&pid, "/bin/sh", nil, nil, args, environ) == 0 else { return -1 }
    var st: Int32 = 0
    waitpid(pid, &st, 0)
    return (st >> 8) & 0xFF
}

func now() -> Double { Date().timeIntervalSince1970 }

func mbps(_ bytes: Int64, _ secs: Double) -> String { String(format: "%.1f", Double(bytes) / 1_048_576 / secs) }

final class Once: Sendable {
    private let fired = Mutex(false)
    func callAsFunction() -> Bool { fired.withLock { f in defer { f = true }; return !f } }
}

func functional(_ ch: SFTPChannel, scratch: String) async throws {
    log("server version: \(await ch.serverVersion)")
    for e in await ch.extensions { log("extension: \(e.name) = \(e.data)") }
    if let l = await ch.limits {
        log("limits: maxPacket=\(l.maxPacket) maxRead=\(l.maxRead) maxWrite=\(l.maxWrite) maxOpenHandles=\(l.maxOpenHandles)")
    }
    let home = try await ch.realpath(".")
    try check(home.hasPrefix("/"), "REALPATH . -> \(home)")
    try check(try await ch.homeDirectory("") == home, "home-directory \"\" == REALPATH .")
    let vfs = try await ch.statvfs(home)
    log("statvfs: \(vfs.availableBytes / 1_048_576) MiB available, namemax \(vfs.namemax)")

    let base = "\(home)/s6-func-\(getpid())"
    try await ch.mkdir(base, permissions: 0o755)
    try check(try await ch.stat(base).isDirectory, "MKDIR + STAT isDirectory")
    try await expectStatus(4, "MKDIR existing") { try await ch.mkdir(base) }

    // small file: OPEN/WRITE/CLOSE, STAT, OPEN/READ/CLOSE
    let a = "\(base)/a.txt", b = "\(base)/b.txt", c = "\(base)/c.txt"
    let hello = Array("hello sftp\n".utf8)
    var h = try await ch.open(a, flags: [.write, .create, .truncate], attrs: FileAttributes(permissions: 0o644))
    try await ch.write(h, offset: 0, data: hello)
    try await ch.closeHandle(h)
    try check(try await ch.stat(a).size == UInt64(hello.count), "WRITE + STAT size")
    h = try await ch.open(a, flags: .read)
    let back = try await ch.read(h, offset: 0, length: 1024)
    let eof = try await ch.read(h, offset: UInt64(hello.count), length: 1024)
    try await ch.closeHandle(h)
    try check(back.map(Array.init) == hello && eof == nil, "READ content + EOF status")

    // SETSTAT chmod
    try await ch.chmod(a, 0o600)
    try check(try await ch.stat(a).permissions.map { $0 & 0o7777 } == 0o600, "SETSTAT chmod 0600")

    // RENAME vs posix-rename
    try await ch.rename(a, to: b)
    try await expectStatus(2, "STAT old name after RENAME") { _ = try await ch.stat(a) }
    h = try await ch.open(c, flags: [.write, .create, .truncate])
    try await ch.closeHandle(h)
    try await expectStatus(4, "RENAME onto existing (v3 / link+unlink)") { try await ch.rename(c, to: b) }
    try await ch.posixRename(c, to: b)
    try check(try await ch.stat(b).size == 0, "posix-rename@openssh.com replaces target")

    // symlink: STAT follows, LSTAT does not
    let link = "\(base)/link"
    try await ch.symlinkOpenSSH(target: b, link: link)
    let ls = try await ch.lstat(link), st = try await ch.stat(link)
    try check(ls.isSymlink && st.isRegular, "LSTAT symlink vs STAT regular (OpenSSH SYMLINK arg order)")
    try check(try await ch.readlink(link) == b, "READLINK")

    // OPENDIR/READDIR/CLOSE
    let names = Set(try await ch.list(base).map(\.name))
    try check(names == [".", "..", "b.txt", "link"], "OPENDIR/READDIR -> \(names.sorted())")

    // error mapping
    try await expectStatus(2, "STAT missing") { _ = try await ch.stat("\(base)/nope") }
    try await expectStatus(4, "RMDIR non-empty") { try await ch.rmdir(base) }

    // copy-data (server-side copy)
    if await ch.hasExtension("copy-data") {
        let big = "\(base)/copy-src"
        let w = try await ch.open(big, flags: [.write, .create, .truncate])
        try await ch.write(w, offset: 0, data: [UInt8](repeating: 7, count: 100_000))
        try await ch.closeHandle(w)
        let src = try await ch.open(big, flags: .read)
        let dst = try await ch.open("\(base)/copy-dst", flags: [.write, .create, .truncate])
        try await ch.copyData(from: src, to: dst)
        try await ch.closeHandle(src); try await ch.closeHandle(dst)
        try check(try await ch.stat("\(base)/copy-dst").size == 100_000, "copy-data 100000 bytes")
        try await ch.remove(big); try await ch.remove("\(base)/copy-dst")
    }

    // 64 MiB pipelined round trip with SHA-256
    let src = "\(scratch)/src64.bin", dst = "\(scratch)/dst64.bin"
    let size = 64 << 20
    var buf = [UInt8](repeating: 0, count: size)
    buf.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, size) }
    FileManager.default.createFile(atPath: src, contents: Data(buf))
    buf = []
    let remoteBig = "\(base)/big64.bin"
    var t0 = now()
    let up = try await ch.upload(src, to: remoteBig)
    let tUp = now() - t0
    t0 = now()
    let down = try await ch.download(remoteBig, to: dst)
    let tDown = now() - t0
    let s1 = try sha256(file: src), s2 = try sha256(file: dst)
    try check(up == size && down == size && s1 == s2, "64 MiB upload \(mbps(up, tUp)) MB/s, download \(mbps(down, tDown)) MB/s, sha256 \(s1.prefix(16))…")
    log("SHA \(s1)")

    // cleanup with REMOVE/RMDIR; big file left for the remote sha256sum check (see `cleanup`)
    try await ch.remove(link)
    try await ch.remove(b)
    log("REMOTE_FILE \(remoteBig)")
    log("REMOTE_DIR \(base)")
}

do {
    let t0 = now()
    let ch = try await SFTPChannel.connect(sshArguments: sshArgs)
    log(String(format: "connected in %.0f ms (ssh pid \(ch.transport.pid))", (now() - t0) * 1000))
    switch command {
    case "functional":
        try await functional(ch, scratch: cmdArgs[0])
    case "probe":
        log("REALPATH . -> \(try await ch.realpath("."))")
    case "cleanup":
        try await ch.remove(cmdArgs[0])
        try await ch.rmdir(cmdArgs[1])
        try await expectStatus(2, "STAT removed dir") { _ = try await ch.stat(cmdArgs[1]) }
    case "upload", "download":
        let opts = TransferOptions(window: Int(cmdArgs[2])!, chunk: Int(cmdArgs[3])!)
        var progress: (@Sendable (Int64) -> Void)?
        if cmdArgs.count >= 6 {
            let after = Int64(cmdArgs[4])!, hook = cmdArgs[5], once = Once()
            progress = { bytes in
                if bytes >= after, once() {
                    log("HOOK at \(bytes) bytes: \(hook) -> exit \(runShell(hook))")
                }
            }
        }
        let start = now()
        let n = command == "upload"
            ? try await ch.upload(cmdArgs[0], to: cmdArgs[1], options: opts, progress: progress)
            : try await ch.download(cmdArgs[0], to: cmdArgs[1], options: opts, progress: progress)
        let secs = now() - start
        log("RESULT \(command) bytes=\(n) secs=\(String(format: "%.2f", secs)) MBps=\(mbps(n, secs)) window=\(opts.window) chunk=\(opts.chunk)")
    default:
        log("unknown command \(command)")
        exit(2)
    }
    await ch.close()
    log("closed: \(await ch.lastError?.description ?? "-")")
} catch {
    log("ERROR \(error)")
    exit(1)
}
