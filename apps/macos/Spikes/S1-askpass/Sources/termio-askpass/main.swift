// The askpass helper. ssh runs it as `termio-askpass "<prompt>"` with SSH_ASKPASS_PROMPT set
// for confirmations. It forwards the prompt to the app and prints the reply on stdout.
// Exit 0 = answered, 1 = cancelled / no app. Never logs the reply.
import AskpassWire
import Darwin
import Foundation

let env = ProcessInfo.processInfo.environment
guard let path = env["TERMIO_ASKPASS_SOCK"], let token = env["TERMIO_ASKPASS_TOKEN"],
      var addr = Socket.address(path)
else { exit(1) }

let fd = socket(AF_UNIX, SOCK_STREAM, 0)
guard fd >= 0 else { exit(1) }
let connected = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
}
guard connected == 0 else { exit(1) }

let args = CommandLine.arguments
let event = args.count > 2 && args[1] == "--event" ? args[2] : nil
let prompt = event == nil && args.count > 1 ? args[1] : ""
let request = AskpassRequest(
    token: token, prompt: prompt, hint: env["SSH_ASKPASS_PROMPT"], parentPID: getppid(), event: event
)
guard var line = try? JSONEncoder().encode(request) else { exit(1) }
line.append(UInt8(ascii: "\n"))
guard Socket.writeAll(fd, line), let reply = Socket.readLine(fd),
      let response = try? JSONDecoder().decode(AskpassResponse.self, from: reply),
      let answer = response.reply
else { exit(1) }
close(fd)
FileHandle.standardOutput.write(Data((answer + "\n").utf8))
exit(0)
