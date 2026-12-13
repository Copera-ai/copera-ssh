import Foundation

/// The "Edit Permissions" model: nine rwx checkboxes plus setuid/setgid/sticky, and an octal field.
public struct PermissionMode: Sendable, Hashable {
    public enum Who: String, Sendable, CaseIterable { case owner, group, others }
    public enum Bit: String, Sendable, CaseIterable { case read, write, execute }

    /// Permission bits only (0o7777).
    public private(set) var mode: UInt32

    public init(mode: UInt32) {
        self.mode = mode & 0o7777
    }

    /// Checkbox binding: `permissions[.group, .write] = true`.
    public subscript(who: Who, bit: Bit) -> Bool {
        get { mode & Self.mask(who, bit) != 0 }
        set { set(Self.mask(who, bit), newValue) }
    }

    public var setuid: Bool {
        get { mode & 0o4000 != 0 }
        set { set(0o4000, newValue) }
    }

    public var setgid: Bool {
        get { mode & 0o2000 != 0 }
        set { set(0o2000, newValue) }
    }

    public var sticky: Bool {
        get { mode & 0o1000 != 0 }
        set { set(0o1000, newValue) }
    }

    /// `755`, or `4755` when a special bit is set.
    public var octal: String {
        let digits = String(mode, radix: 8)
        let width = mode > 0o777 ? 4 : 3
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    /// Accepts 3 or 4 octal digits (`644`, `0644`, `2775`). Returns false and changes nothing otherwise.
    @discardableResult
    public mutating func setOctal(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard (3 ... 4).contains(trimmed.count),
              trimmed.allSatisfy({ ("0" ... "7").contains($0) }),
              let value = UInt32(trimmed, radix: 8) else { return false }
        mode = value
        return true
    }

    /// `rwxr-xr-x` (nine characters, no file type).
    public var symbolic: String { String(FileMode.symbolic(mode).dropFirst()) }

    private mutating func set(_ bits: UInt32, _ on: Bool) {
        if on { mode |= bits } else { mode &= ~bits }
    }

    private static func mask(_ who: Who, _ bit: Bit) -> UInt32 {
        let shift: UInt32 = switch who {
        case .owner: 6
        case .group: 3
        case .others: 0
        }
        let value: UInt32 = switch bit {
        case .read: 0o4
        case .write: 0o2
        case .execute: 0o1
        }
        return value << shift
    }
}
