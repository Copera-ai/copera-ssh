import Foundation

public typealias TransferID = UUID

public enum TransferDirection: String, Sendable, Hashable {
    /// This Mac → a server.
    case upload
    /// A server → this Mac.
    case download
    /// Server → server: the same host or two different ones, streamed with no temp file.
    case remoteCopy
    /// This Mac → this Mac.
    case localCopy
}

/// One side of a transfer: this Mac, or a specific SFTP session.
public enum TransferLocation: Sendable, Hashable {
    case local
    case remote(SFTPClient)

    public var isRemote: Bool {
        if case .remote = self { return true }
        return false
    }

    public static func == (lhs: TransferLocation, rhs: TransferLocation) -> Bool {
        switch (lhs, rhs) {
        case (.local, .local): true
        case let (.remote(left), .remote(right)): left === right
        default: false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .local: hasher.combine(0)
        case let .remote(client): hasher.combine(ObjectIdentifier(client))
        }
    }
}

/// One top-level item to copy: a file or a directory (copied recursively).
public struct TransferRequest: Sendable, Hashable {
    public var direction: TransferDirection
    /// Absolute source path, on `source`.
    public var sourcePath: String
    /// Absolute destination directory, on `destination`; the item keeps its name unless a conflict renames it.
    public var destinationDirectory: String
    /// Explicit source side; nil means "this Mac" or the queue's own client, from `direction`.
    public var source: TransferLocation?
    /// Explicit destination side; nil means "this Mac" or the queue's own client, from `direction`.
    public var destination: TransferLocation?

    /// Between this Mac and the queue's client (`.upload`, `.download`), within the queue's server
    /// (`.remoteCopy`) or within this Mac (`.localCopy`).
    public init(direction: TransferDirection, sourcePath: String, destinationDirectory: String) {
        self.direction = direction
        self.sourcePath = sourcePath
        self.destinationDirectory = destinationDirectory
    }

    /// Between any two sides, e.g. `.remote(hostA)` → `.remote(hostB)`. The direction follows from them.
    public init(source: TransferLocation, sourcePath: String, destination: TransferLocation, destinationDirectory: String) {
        switch (source.isRemote, destination.isRemote) {
        case (false, true): direction = .upload
        case (true, false): direction = .download
        case (true, true): direction = .remoteCopy
        case (false, false): direction = .localCopy
        }
        self.sourcePath = sourcePath
        self.destinationDirectory = destinationDirectory
        self.source = source
        self.destination = destination
    }
}

/// What `BrowserModel` needs from a queue. `TransferQueue` conforms; tests can fake it.
public protocol TransferEnqueuing: Sendable {
    @discardableResult
    func enqueue(_ request: TransferRequest) async -> TransferID
}

public enum TransferState: Sendable, Equatable {
    case queued, running, completed, cancelled
    /// The destination existed and the conflict decision was "skip".
    case skipped
    case failed(SFTPError)

    public var isFinished: Bool {
        switch self {
        case .queued, .running: false
        default: true
        }
    }
}

public struct RenamedItem: Sendable, Equatable {
    /// Relative to the transferred folder, with the source's names.
    public var path: String
    /// Its name at the destination.
    public var name: String

    public init(path: String, name: String) {
        self.path = path
        self.name = name
    }
}

/// A snapshot of one top-level transfer, streamed from `TransferQueue.updates()`.
public struct TransferProgress: Sendable, Equatable, Identifiable {
    public let id: TransferID
    public let request: TransferRequest
    /// Display name (the source's last path component).
    public var name: String
    /// Where the item lands (differs from `request` after "keep both").
    public var destinationPath: String
    public var state: TransferState = .queued
    public var bytesDone: Int64 = 0
    /// Total bytes; 0 until a directory has been scanned.
    public var bytesTotal: Int64 = 0
    public var filesDone = 0
    public var filesTotal = 0
    /// The file being copied inside a directory transfer (relative path).
    public var currentFile: String?
    /// Smoothed rate in bytes per second.
    public var bytesPerSecond: Double = 0
    /// Seconds left at the current rate; nil while unknown.
    public var estimatedTimeRemaining: TimeInterval?
    /// Symlinks found inside a directory transfer and not copied (paths relative to the item).
    public var skippedSymlinks: [String] = []
    /// Devices, pipes and entries the server gives no type for, found inside a directory transfer and
    /// not copied (paths relative to the item).
    public var skippedOthers: [String] = []

    /// Items inside a directory transfer that got another name, because the destination takes theirs for
    /// that of another item.
    public var renamed: [RenamedItem] = []

    public var skippedSymlinkCount: Int { skippedSymlinks.count }

    public init(
        id: TransferID, request: TransferRequest, name: String, destinationPath: String,
        state: TransferState = .queued, bytesDone: Int64 = 0, bytesTotal: Int64 = 0, filesDone: Int = 0,
        filesTotal: Int = 0, currentFile: String? = nil, bytesPerSecond: Double = 0,
        estimatedTimeRemaining: TimeInterval? = nil, skippedSymlinks: [String] = [], skippedOthers: [String] = [],
        renamed: [RenamedItem] = []
    ) {
        self.id = id
        self.request = request
        self.name = name
        self.destinationPath = destinationPath
        self.state = state
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.filesDone = filesDone
        self.filesTotal = filesTotal
        self.currentFile = currentFile
        self.bytesPerSecond = bytesPerSecond
        self.estimatedTimeRemaining = estimatedTimeRemaining
        self.skippedSymlinks = skippedSymlinks
        self.skippedOthers = skippedOthers
        self.renamed = renamed
    }

    public var fractionCompleted: Double {
        bytesTotal > 0 ? min(1, Double(bytesDone) / Double(bytesTotal)) : (state == .completed ? 1 : 0)
    }
}

/// Handed to the conflict callback when the destination already exists.
public struct TransferConflict: Sendable, Equatable {
    public var transferID: TransferID
    public var direction: TransferDirection
    public var name: String
    public var destinationPath: String
    public var sourceIsDirectory: Bool
    public var existingIsDirectory: Bool
    public var sourceSize: UInt64
    public var existingSize: UInt64
    public var sourceModified: Date?
    public var existingModified: Date?
    /// The two are of different kinds, such as a file and a folder: overwriting deletes what is there.
    /// Never answered by an earlier "apply to all".
    public var replacesOtherKind: Bool
    /// After `.overwrite` this file, or files in this folder, are written over directly, so stopping the
    /// transfer or losing the connection loses them. Tell the user before they choose.
    public var stoppingLosesExisting: Bool

    public init(
        transferID: TransferID, direction: TransferDirection, name: String, destinationPath: String,
        sourceIsDirectory: Bool = false, existingIsDirectory: Bool = false, sourceSize: UInt64 = 0,
        existingSize: UInt64 = 0, sourceModified: Date? = nil, existingModified: Date? = nil,
        replacesOtherKind: Bool = false, stoppingLosesExisting: Bool = false
    ) {
        self.transferID = transferID
        self.direction = direction
        self.name = name
        self.destinationPath = destinationPath
        self.sourceIsDirectory = sourceIsDirectory
        self.existingIsDirectory = existingIsDirectory
        self.sourceSize = sourceSize
        self.existingSize = existingSize
        self.sourceModified = sourceModified
        self.existingModified = existingModified
        self.replacesOtherKind = replacesOtherKind
        self.stoppingLosesExisting = stoppingLosesExisting
    }
}

public enum ConflictResolution: String, Sendable, Equatable {
    /// Replace a file; merge into an existing directory.
    case overwrite
    case skip
    /// Copy under a new name (`name 2.ext`).
    case keepBoth
    /// Cancel this transfer.
    case cancel
}

public struct ConflictDecision: Sendable, Equatable {
    public var resolution: ConflictResolution
    /// Use the same answer for every later conflict in this queue, except where a file would replace a
    /// folder or the like (`TransferConflict.replacesOtherKind`): those are always asked.
    public var applyToAll: Bool

    public init(_ resolution: ConflictResolution, applyToAll: Bool = false) {
        self.resolution = resolution
        self.applyToAll = applyToAll
    }
}

public enum ConflictPolicy: Sendable, Equatable {
    /// Call the conflict handler (fails with `.destinationExists` when there is none).
    case ask
    /// Answers for the user, except that nothing of another kind is replaced unasked.
    case always(ConflictResolution)
}

/// What happens to a half-written file when a transfer is cancelled or fails.
public enum PartialFilePolicy: Sendable, Equatable {
    case remove, keep
}

public typealias ConflictHandler = @Sendable (TransferConflict) async -> ConflictDecision

public struct TransferQueueOptions: Sendable, Equatable {
    /// Top-level transfers running at once (each one is itself pipelined).
    public var maxConcurrent: Int
    public var conflictPolicy: ConflictPolicy
    public var partialFilePolicy: PartialFilePolicy
    /// Copy modification times to the destination.
    public var preserveModificationTime: Bool
    /// Copy permission bits (0o777) to the destination.
    public var preservePermissions: Bool
    public var tuning: SFTPTransferTuning
    /// Minimum interval between progress snapshots of one transfer.
    public var progressInterval: Duration

    public init(
        maxConcurrent: Int = 2, conflictPolicy: ConflictPolicy = .ask, partialFilePolicy: PartialFilePolicy = .remove,
        preserveModificationTime: Bool = true, preservePermissions: Bool = true,
        tuning: SFTPTransferTuning = .automatic, progressInterval: Duration = .milliseconds(100)
    ) {
        self.maxConcurrent = max(1, maxConcurrent)
        self.conflictPolicy = conflictPolicy
        self.partialFilePolicy = partialFilePolicy
        self.preserveModificationTime = preserveModificationTime
        self.preservePermissions = preservePermissions
        self.tuning = tuning
        self.progressInterval = progressInterval
    }
}
