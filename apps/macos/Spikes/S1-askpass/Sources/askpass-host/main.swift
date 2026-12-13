// Plays the app side of the askpass IPC for the spikes.
//
//   askpass-host --rules <file> [--log <jsonl>] [--stdin-pipe] [--on-event name=text]...
//                [--kill-after-event name=seconds] -- <ssh args...>
//
// Rules file: one rule per line, `uses<TAB>regex<TAB>reply`, first live match wins.
//   uses   number of times the rule may fire, or `*`
//   regex  matched against "<hint or ->|<prompt>", e.g. `confirm\|.*continue connecting`
//   reply  literal text, `!cancel` (helper exits 1) or `!totp:<base32 secret>`
// Every prompt/event is appended to the log as one JSON line. Exit status = ssh's.
import AskpassWire
import CryptoKit
import Darwin
import Foundation

struct Rule {
    var uses: Int?
    let regex: NSRegularExpression
    let reply: String
}

final class State: @unchecked Sendable {
    private let lock = NSLock()
    private var rules: [Rule]
    let token: String
    let start = Date()
    let logURL: URL?
    var onEvent: [String: String] = [:]
    var stdinHandle: FileHandle?

    init(rules: [Rule], token: String, logURL: URL?) {
        self.rules = rules
        self.token = token
        self.logURL = logURL
    }

    func answer(_ req: AskpassRequest) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let subject = "\(req.hint ?? "-")|\(req.prompt)"
        let range = NSRange(subject.startIndex..., in: subject)
        for i in rules.indices where rules[i].uses != 0 {
            guard rules[i].regex.firstMatch(in: subject, range: range) != nil else { continue }
            if let n = rules[i].uses { rules[i].uses = n - 1 }
            let reply = rules[i].reply
            log(["kind": "prompt", "hint": req.hint ?? "", "prompt": req.prompt,
                 "answer": reply == "!cancel" ? "cancel" : "reply", "ppid": "\(req.parentPID)"])
            if reply == "!cancel" { return nil }
            if reply.hasPrefix("!totp:") { return totp(String(reply.dropFirst(6))) }
            return reply
        }
        log(["kind": "prompt", "hint": req.hint ?? "", "prompt": req.prompt, "answer": "nomatch"])
        return nil
    }

    func event(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        log(["kind": "event", "event": name])
        if let text = onEvent[name], let handle = stdinHandle {
            try? handle.write(contentsOf: Data(text.utf8))
            log(["kind": "typed", "event": name, "text": text])
        }
    }

    func log(_ fields: [String: String]) {
        var f = fields
        f["ms"] = String(Int(Date().timeIntervalSince(start) * 1000))
        guard let url = logURL, var line = try? JSONSerialization.data(withJSONObject: f, options: .sortedKeys)
        else { return }
        line.append(UInt8(ascii: "\n"))
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(line)
            try? h.close()
        } else {
            try? line.write(to: url)
        }
    }
}

func totp(_ base32: String, at date: Date = Date()) -> String {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    var bits = 0, value = 0
    var key = [UInt8]()
    for ch in base32.uppercased() {
        guard let idx = alphabet.firstIndex(of: ch) else { continue }
        value = (value << 5) | idx
        bits += 5
        if bits >= 8 {
            key.append(UInt8((value >> (bits - 8)) & 0xFF))
            bits -= 8
        }
    }
    var counter = UInt64(date.timeIntervalSince1970 / 30).bigEndian
    let msg = withUnsafeBytes(of: &counter) { Data($0) }
    let mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: msg, using: SymmetricKey(data: key)))
    let off = Int(mac[19] & 0x0F)
    let code = (UInt32(mac[off] & 0x7F) << 24 | UInt32(mac[off + 1]) << 16
        | UInt32(mac[off + 2]) << 8 | UInt32(mac[off + 3])) % 1_000_000
    return String(format: "%06u", code)
}

func randomToken() -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    return bytes.map { String(format: "%02x", $0) }.joined()
}

func constantTimeEqual(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8), y = Array(b.utf8)
    guard x.count == y.count else { return false }
    return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
}

// MARK: - Arguments

var args = Array(CommandLine.arguments.dropFirst())
var rulesPath: String?, logPath: String?, stdinPipe = false
var onEvent: [String: String] = [:]
var killAfter: [String: Double] = [:]
while let a = args.first, a != "--" {
    args.removeFirst()
    switch a {
    case "--rules": rulesPath = args.removeFirst()
    case "--log": logPath = args.removeFirst()
    case "--stdin-pipe": stdinPipe = true
    case "--on-event":
        let kv = args.removeFirst().split(separator: "=", maxSplits: 1).map(String.init)
        onEvent[kv[0]] = kv[1].replacingOccurrences(of: "\\n", with: "\n")
    case "--kill-after-event":
        let kv = args.removeFirst().split(separator: "=", maxSplits: 1).map(String.init)
        killAfter[kv[0]] = Double(kv[1]) ?? 1
    default: FileHandle.standardError.write(Data("unknown option \(a)\n".utf8)); exit(64)
    }
}
if args.first == "--" { args.removeFirst() }
guard !args.isEmpty else { FileHandle.standardError.write(Data("missing ssh args\n".utf8)); exit(64) }

var rules = [Rule]()
if let rulesPath, let text = try? String(contentsOfFile: rulesPath, encoding: .utf8) {
    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
        let parts = line.split(separator: "\t", maxSplits: 2).map(String.init)
        guard parts.count == 3, let re = try? NSRegularExpression(pattern: parts[1]) else { continue }
        rules.append(Rule(uses: parts[0] == "*" ? nil : Int(parts[0]), regex: re, reply: parts[2]))
    }
}

// MARK: - Socket (0700 dir under /tmp: $TMPDIR is too long for sun_path on some setups)

let dir = "/tmp/tap-\(getpid())"
mkdir(dir, 0o700)
let sockPath = "\(dir)/s"
unlink(sockPath)
let state = State(rules: rules, token: randomToken(), logURL: logPath.map { URL(fileURLWithPath: $0) })
state.onEvent = onEvent

let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
guard var addr = Socket.address(sockPath) else { exit(70) }
let bound = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
}
guard bound == 0, listen(listenFD, 16) == 0 else { perror("bind"); exit(70) }

let killQueue = DispatchQueue(label: "kill")
let killAfterEvent = killAfter
nonisolated(unsafe) var sshPID: Int32 = 0

Thread.detachNewThread {
    while true {
        let fd = accept(listenFD, nil, nil)
        if fd < 0 { continue }
        // Only our own uid may talk to us; the token proves it is a helper we launched.
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { close(fd); continue }
        guard let line = Socket.readLine(fd),
              let req = try? JSONDecoder().decode(AskpassRequest.self, from: line),
              constantTimeEqual(req.token, state.token)
        else { state.log(["kind": "rejected"]); close(fd); continue }
        var reply: String?
        if let event = req.event {
            state.event(event)
            if let secs = killAfterEvent[event] {
                killQueue.asyncAfter(deadline: .now() + secs) { kill(sshPID, SIGTERM) }
            }
        } else {
            reply = state.answer(req)
        }
        if var out = try? JSONEncoder().encode(AskpassResponse(reply: reply)) {
            out.append(UInt8(ascii: "\n"))
            _ = Socket.writeAll(fd, out)
        }
        close(fd)
    }
}

// MARK: - ssh

let helper = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    .appendingPathComponent("termio-askpass").path
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
proc.arguments = args
var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "USER": NSUserName(),
           "LANG": "en_US.UTF-8", "SSH_ASKPASS": helper, "SSH_ASKPASS_REQUIRE": "force",
           "TERMIO_ASKPASS_SOCK": sockPath, "TERMIO_ASKPASS_TOKEN": state.token]
// Exactly this environment: no SSH_AUTH_SOCK, no DISPLAY.
if let extra = ProcessInfo.processInfo.environment["S_EXTRA_ENV"] {
    for kv in extra.split(separator: ",") {
        let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
        if p.count == 2 { env[p[0]] = p[1] }
    }
}
proc.environment = env
let inPipe = Pipe()
if stdinPipe {
    proc.standardInput = inPipe
    state.stdinHandle = inPipe.fileHandleForWriting
} else {
    proc.standardInput = FileHandle.nullDevice
}
do { try proc.run() } catch { perror("spawn"); exit(70) }
sshPID = proc.processIdentifier
state.log(["kind": "spawned"])
proc.waitUntilExit()
state.log(["kind": "exit", "status": "\(proc.terminationStatus)",
           "reason": proc.terminationReason == .exit ? "exit" : "signal"])
close(listenFD)
unlink(sockPath)
rmdir(dir)
exit(proc.terminationStatus)
