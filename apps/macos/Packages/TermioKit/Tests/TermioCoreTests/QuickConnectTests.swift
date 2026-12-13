@testable import TermioCore
import Testing

struct QuickConnectTests {
    @Test(arguments: [
        ("ssh deploy@web.example.com -p 2222", QuickConnectTarget(username: "deploy", address: "web.example.com", port: 2222)),
        ("deploy@web.example.com:2200", QuickConnectTarget(username: "deploy", address: "web.example.com", port: 2200)),
        ("web.example.com", QuickConnectTarget(address: "web.example.com")),
        ("  192.0.2.12  ", QuickConnectTarget(address: "192.0.2.12")),
        ("-l deploy web.example.com", QuickConnectTarget(username: "deploy", address: "web.example.com")),
        ("ssh -p 2022 -l ops 198.51.100.4", QuickConnectTarget(username: "ops", address: "198.51.100.4", port: 2022)),
        ("[2001:db8::1]:2222", QuickConnectTarget(address: "2001:db8::1", port: 2222)),
        ("ops@[2001:db8::1]", QuickConnectTarget(username: "ops", address: "2001:db8::1")),
        ("2001:db8::1", QuickConnectTarget(address: "2001:db8::1")),
        ("ssh -p 2222 web.example.com:2200", QuickConnectTarget(address: "web.example.com", port: 2222)),
        ("ssh -l ops deploy@web.example.com", QuickConnectTarget(username: "ops", address: "web.example.com")),
        ("first@second@web.example.com", QuickConnectTarget(username: "first@second", address: "web.example.com")),
    ])
    func parses(_ text: String, _ expected: QuickConnectTarget) {
        #expect(QuickConnectTarget.parse(text) == expected)
    }

    @Test(arguments: [
        "", "   ", "ssh", "-x host.example.com", "web.example.com:99999", "web.example.com:0", "web.example.com:",
        "web.example.com:port", "a b", "ssh -p", "ssh -p abc web.example.com", "ssh -p 70000 web.example.com",
        "-l", "@web.example.com", "deploy@", "[2001:db8::1]:99999", "[2001:db8::1]x", "web.example.com/path",
        "[::1", // regression: unclosed bracket
    ])
    func rejects(_ text: String) {
        #expect(QuickConnectTarget.parse(text) == nil)
    }

    @Test func title() {
        #expect(QuickConnectTarget(address: "web.example.com").title == "web.example.com")
        #expect(QuickConnectTarget(username: "deploy", address: "web.example.com", port: 22).title == "deploy@web.example.com")
        #expect(QuickConnectTarget(username: "deploy", address: "web.example.com", port: 2222).title == "deploy@web.example.com:2222")
    }
}
