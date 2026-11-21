import Foundation
import Darwin

struct ScanStats: Sendable {
    var files = 0
    var directories = 0
    var hardLinkDuplicates = 0
    var cloudPlaceholders = 0
    var otherVolumesSkipped = 0
    var unreadablePaths: [String] = []
    var duration: TimeInterval = 0

    mutating func merge(_ other: ScanStats) {
        files += other.files
        directories += other.directories
        hardLinkDuplicates += other.hardLinkDuplicates
        cloudPlaceholders += other.cloudPlaceholders
        otherVolumesSkipped += other.otherVolumesSkipped
        unreadablePaths += other.unreadablePaths
    }
}

enum ScanError: LocalizedError {
    case cannotRead(String, Int32)
    case cancelled

    var errorDescription: String? {
        switch self {
        case let .cannotRead(path, code): "Couldn't read \(path): \(String(cString: strerror(code)))"
        case .cancelled: "Scan cancelled"
        }
    }
}

/// Thread-safe progress shared between the scanning threads and the UI.
final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var files = 0
    private var bytes: Int64 = 0
    private var currentPath = ""
    private var cancelled = false

    /// Workers report increments since their last report.
    func add(files: Int, bytes: Int64, path: String) {
        lock.lock(); defer { lock.unlock() }
        self.files += files
        self.bytes += bytes
        self.currentPath = path
    }

    func snapshot() -> (files: Int, bytes: Int64, path: String) {
        lock.lock(); defer { lock.unlock() }
        return (files, bytes, currentPath)
    }

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

/// Hard links are one file with several names. Like `du`, we count the space once, but we charge it
/// to the alphabetically-first path rather than to whichever name the scan happened to reach first.
/// Parallel scans reach names in a different order every run, and stable attribution keeps
/// scan-to-scan comparisons from showing phantom changes.
final class HardLinkGroups: @unchecked Sendable {
    private struct InodeKey: Hashable { let device: Int32; let inode: UInt64 }
    private let lock = NSLock()
    private var groups: [InodeKey: [FileNode]] = [:]

    /// Record a file whose link count is > 1. Its `allocatedSize` should be its full size.
    func add(_ node: FileNode, device: Int32, inode: UInt64) {
        lock.lock(); defer { lock.unlock() }
        groups[InodeKey(device: device, inode: inode), default: []].append(node)
    }

    /// Zeroes every name but the canonical one. Call before folder totals are computed.
    /// Returns the number of extra names (duplicates).
    func resolve() -> Int {
        lock.lock(); defer { lock.unlock() }
        var duplicates = 0
        for (_, nodes) in groups where nodes.count > 1 {
            let canonical = nodes.min { $0.path < $1.path }!
            for node in nodes where node !== canonical {
                node.allocatedSize = 0
                node.isHardLinkDuplicate = true
                duplicates += 1
            }
        }
        return duplicates
    }
}
