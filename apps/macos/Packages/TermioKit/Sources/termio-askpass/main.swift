// termio-askpass: OpenSSH runs it as `SSH_ASKPASS` (with SSH_ASKPASS_REQUIRE=force) and, through
// `LocalCommand`, as `termio-askpass --event authenticated`. It forwards the prompt to the app over
// the Unix socket in TERMIO_ASKPASS_SOCK, authenticated by TERMIO_ASKPASS_TOKEN, and prints the
// reply on stdout. Exit 0 = answered, 1 = cancelled or no app. It never logs the reply.
// Wire format (docs/spikes.md S1): one JSON line each way, one exchange per connection.
// No dependencies beyond Foundation/Darwin.
import Darwin
import Foundation

struct Request: Encodable {
    var v = 1
    var token: String
    var prompt: String
    var hint: String?
    var parentPID: Int32
    var event: String?
}

struct Response: Decodable {
    var reply: String?
}

func connectSocket(_ path: String) -> Int32? {
    var addr = sockaddr_un()
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
    addr.sun_family = sa_family_t(AF_UNIX)
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.copyBytes(from: bytes)
        raw[bytes.count] = 0
    }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    let result = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard result == 0 else {
        close(fd)
        return nil
    }
    return fd
}

func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let count = write(fd, raw.baseAddress! + offset, raw.count - offset)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { return false }
            offset += count
        }
        return true
    }
}

func readLine(_ fd: Int32) -> Data? {
    var data = Data()
    var byte: UInt8 = 0
    while data.count < 1 << 20 {
        let count = read(fd, &byte, 1)
        if count < 0, errno == EINTR { continue }
        if count <= 0 { return nil }
        if byte == UInt8(ascii: "\n") { return data }
        data.append(byte)
    }
    return nil
}

signal(SIGPIPE, SIG_IGN)
let env = ProcessInfo.processInfo.environment
guard let path = env["TERMIO_ASKPASS_SOCK"], let token = env["TERMIO_ASKPASS_TOKEN"],
      let fd = connectSocket(path)
else { exit(1) }

let args = CommandLine.arguments
let event = args.count > 2 && args[1] == "--event" ? args[2] : nil
let request = Request(
    token: token, prompt: event == nil && args.count > 1 ? args[1] : "", hint: env["SSH_ASKPASS_PROMPT"],
    parentPID: getppid(), event: event
)
guard var line = try? JSONEncoder().encode(request) else { exit(1) }
line.append(UInt8(ascii: "\n"))
guard writeAll(fd, line), let replyLine = readLine(fd),
      let response = try? JSONDecoder().decode(Response.self, from: replyLine)
else { exit(1) }
close(fd)
if event != nil { exit(0) }
guard let answer = response.reply else { exit(1) }
FileHandle.standardOutput.write(Data((answer + "\n").utf8))
exit(0)
