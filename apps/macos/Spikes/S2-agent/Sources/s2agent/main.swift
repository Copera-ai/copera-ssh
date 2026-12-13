import CryptoKit
import Foundation

// Usage (private key bytes always arrive on stdin, simulating the vault's in-memory plaintext):
//   s2agent parse                     < key   -> "<type> <fingerprint> <comment>"
//   s2agent <sock> add [lifetimeSec]  < key
//   s2agent <sock> remove             < key
//   s2agent <sock> remove-all
//   s2agent <sock> list               -> "<fingerprint> <comment>" per identity
// Exit codes: 0 ok, 2 usage, 3 key error, 4 agent error.

func fingerprint(_ blob: [UInt8]) -> String {
    "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
}

func readKeyFromStdin() throws -> OpenSSHPrivateKey {
    var pem = [UInt8](FileHandle.standardInput.readDataToEndOfFile())
    defer { for index in pem.indices { pem[index] = 0 } }
    return try OpenSSHPrivateKey(pem: pem)
}

func fail(_ code: Int32, _ message: String) -> Never {
    FileHandle.standardError.write(Data("s2agent: \(message)\n".utf8))
    exit(code)
}

let args = Array(CommandLine.arguments.dropFirst())
guard let first = args.first else { fail(2, "usage: s2agent parse | <sock> add|remove|remove-all|list") }

do {
    if first == "parse" {
        let key = try readKeyFromStdin()
        print("\(key.type) \(key.fingerprint) \(key.comment)")
        exit(0)
    }
    guard args.count >= 2 else { fail(2, "missing command") }
    let client = try AgentClient(socketPath: first)
    switch args[1] {
    case "add":
        let lifetime = args.count > 2 ? UInt32(args[2]) : nil
        let key = try readKeyFromStdin()
        try client.add(key, lifetime: lifetime)
        print("added \(key.type) \(key.fingerprint)" + (lifetime.map { " lifetime=\($0)s" } ?? ""))
    case "remove":
        let key = try readKeyFromStdin()
        try client.remove(publicBlob: key.publicBlob)
        print("removed \(key.fingerprint)")
    case "remove-all":
        try client.removeAll()
        print("removed all")
    case "list":
        for identity in try client.identities() {
            print("\(fingerprint(identity.blob)) \(identity.comment)")
        }
    default:
        fail(2, "unknown command \(args[1])")
    }
} catch let error as KeyError {
    fail(3, error.description)
} catch {
    fail(4, "\(error)")
}
