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
