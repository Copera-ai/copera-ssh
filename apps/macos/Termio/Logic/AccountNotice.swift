/// A short message at the bottom of the window.
struct AccountNotice: Equatable, Sendable, ExpressibleByStringInterpolation {
    var text: String
    /// Something did not go as wanted, or ended.
    var isWarning = false

    init(_ text: String, isWarning: Bool = false) {
        self.text = text
        self.isWarning = isWarning
    }

    init(stringLiteral text: String) { self.init(text) }

    static func warning(_ text: String) -> Self { Self(text, isWarning: true) }

    var symbol: String { isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill" }
}
