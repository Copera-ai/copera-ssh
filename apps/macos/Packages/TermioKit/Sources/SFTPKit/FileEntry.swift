import Foundation

/// One row of either pane (local or remote). Paths are POSIX strings on both sides.
public struct FileEntry: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        case directory, file, symlink, other
    }

    public var id: String { path }
    public var name: String
    /// Absolute path.
    public var path: String
    public var kind: Kind
    public var size: UInt64
    public var modified: Date?
    /// Full `st_mode`: file type bits plus permission bits.
    public var mode: UInt32
    public var uid: UInt32?
    public var gid: UInt32?
    /// Where a symlink points (as stored, possibly relative). nil for other kinds.
    public var symlinkTarget: String?
    /// For a symlink: whether it resolves to a directory (so "Open" navigates into it).
    public var targetIsDirectory: Bool

    public init(
        name: String, path: String, kind: Kind, size: UInt64 = 0, modified: Date? = nil,
        mode: UInt32 = 0, uid: UInt32? = nil, gid: UInt32? = nil,
        symlinkTarget: String? = nil, targetIsDirectory: Bool = false
    ) {
        self.name = name
        self.path = path
        self.kind = kind
        self.size = size
        self.modified = modified
        self.mode = mode
        self.uid = uid
        self.gid = gid
        self.symlinkTarget = symlinkTarget
        self.targetIsDirectory = targetIsDirectory
    }

    /// Dot files are hidden unless "Show Hidden Files" is on.
    public var isHidden: Bool { name.hasPrefix(".") }
    /// Directories and symlinks to directories open by navigating.
    public var isNavigable: Bool { kind == .directory || (kind == .symlink && targetIsDirectory) }
    /// Permission bits only (0o7777).
    public var permissions: UInt32 { mode & 0o7777 }
    /// `ls -l` style, e.g. `drwxr-xr-x`.
    public var permissionsString: String { FileMode.symbolic(mode) }

    public static func kind(forMode mode: UInt32) -> Kind {
        switch mode & FileMode.typeMask {
        case FileMode.directory: .directory
        case FileMode.regular: .file
        case FileMode.symlink: .symlink
        default: .other
        }
    }
}

/// `st_mode` helpers shared by both panes.
public enum FileMode {
    public static let typeMask: UInt32 = 0o170000
    public static let directory: UInt32 = 0o040000
    public static let regular: UInt32 = 0o100000
    public static let symlink: UInt32 = 0o120000

    /// `drwxr-xr-x`, with `s`/`S` and `t`/`T` for setuid, setgid and sticky bits.
    public static func symbolic(_ mode: UInt32) -> String {
        let type: Character = switch mode & typeMask {
        case directory: "d"
        case symlink: "l"
        case 0o020000: "c"
        case 0o060000: "b"
        case 0o010000: "p"
        case 0o140000: "s"
        default: "-"
        }
        var out = String(type)
        let special: [(UInt32, Character, Character)] = [(0o4000, "s", "S"), (0o2000, "s", "S"), (0o1000, "t", "T")]
        for (index, shift) in [6, 3, 0].enumerated() {
            let bits = (mode >> UInt32(shift)) & 0o7
            out.append(bits & 0o4 != 0 ? "r" : "-")
            out.append(bits & 0o2 != 0 ? "w" : "-")
            let exec = bits & 0o1 != 0
            let (flag, on, off) = special[index]
            if mode & flag != 0 {
                out.append(exec ? on : off)
            } else {
                out.append(exec ? "x" : "-")
            }
        }
        return out
    }
}
