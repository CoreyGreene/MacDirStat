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

/// Thread-safe progress shared between the scanning thread and the UI.
final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var files = 0
    private var bytes: Int64 = 0
    private var currentPath = ""
    private var cancelled = false

    func report(files: Int, bytes: Int64, path: String) {
        lock.lock(); defer { lock.unlock() }
        self.files = files; self.bytes = bytes; self.currentPath = path
    }

    func snapshot() -> (files: Int, bytes: Int64, path: String) {
        lock.lock(); defer { lock.unlock() }
        return (files, bytes, currentPath)
    }

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

/// Walks a folder with POSIX calls (opendir/readdir/fstatat) and builds a `FileNode` tree.
///
/// Sizes are "on disk" (st_blocks * 512), the same number `du` reports:
/// - Hard links are counted once (like `du`).
/// - Symlinks are never followed.
/// - Other volumes (mounted disks inside the folder) are skipped.
/// - iCloud "dataless" placeholders are flagged; they use ~0 bytes locally.
final class DirectoryScanner {
    private struct InodeKey: Hashable { let device: Int32; let inode: UInt64 }

    /// st_flags bit for files whose contents live only in the cloud (SF_DATALESS).
    private static let datalessFlag: UInt32 = 0x4000_0000

    private let progress: ScanProgress?
    private var stats = ScanStats()
    private var seenHardLinks = Set<InodeKey>()
    private var rootDevice: Int32 = 0
    private var bytesSeen: Int64 = 0
    private var lastReportedFiles = 0

    init(progress: ScanProgress? = nil) {
        self.progress = progress
    }

    /// Runs a scan on a dedicated thread with a large stack (deep folder trees recurse deeply).
    static func scanInBackground(path: String, progress: ScanProgress) async throws -> (FileNode, ScanStats) {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                do {
                    let result = try DirectoryScanner(progress: progress).scan(path: path)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            thread.stackSize = 64 << 20
            thread.qualityOfService = .userInitiated
            thread.name = "Winderstat scanner"
            thread.start()
        }
    }

    func scan(path rawPath: String) throws -> (FileNode, ScanStats) {
        let start = Date()
        let path = (rawPath as NSString).standardizingPath
        var info = stat()
        guard lstat(path, &info) == 0 else { throw ScanError.cannotRead(path, errno) }
        rootDevice = info.st_dev

        let root: FileNode
        if (info.st_mode & S_IFMT) == S_IFDIR {
            root = FileNode(name: path, kind: .directory)
            root.allocatedSize = Int64(info.st_blocks) * 512
            bytesSeen += root.allocatedSize
            stats.directories += 1
            try scanDirectory(root, path: path)
        } else {
            root = FileNode(name: path, kind: .file)
            record(file: root, info: info)
        }

        stats.duration = Date().timeIntervalSince(start)
        progress?.report(files: stats.files, bytes: bytesSeen, path: path)
        return (root, stats)
    }

    private func scanDirectory(_ node: FileNode, path: String) throws {
        if progress?.isCancelled == true { throw ScanError.cancelled }

        guard let dir = opendir(path) else {
            node.unreadable = true
            stats.unreadablePaths.append(path)
            return
        }
        let dirFD = dirfd(dir)
        var children: [FileNode] = []
        var subdirectories: [(FileNode, String)] = []

        while let entry = readdir(dir) {
            let name = withUnsafeMutablePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }

            var info = stat()
            guard fstatat(dirFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue } // vanished mid-scan
            let type = info.st_mode & S_IFMT
            let childPath = path.hasSuffix("/") ? path + name : path + "/" + name

            if type == S_IFDIR {
                if info.st_dev != rootDevice {
                    stats.otherVolumesSkipped += 1
                    continue
                }
                let child = FileNode(name: name, kind: .directory)
                child.allocatedSize = Int64(info.st_blocks) * 512 // the folder entry itself
                bytesSeen += child.allocatedSize
                stats.directories += 1
                children.append(child)
                subdirectories.append((child, childPath))
            } else {
                let child = FileNode(name: name, kind: type == S_IFLNK ? .symlink : .file)
                record(file: child, info: info)
                children.append(child)
            }
        }
        closedir(dir)

        for (child, childPath) in subdirectories {
            try scanDirectory(child, path: childPath)
        }

        var allocated = node.allocatedSize
        var logical: Int64 = 0
        var files = 0
        for child in children {
            child.parent = node
            allocated += child.allocatedSize
            logical += child.logicalSize
            files += child.fileCount
        }
        children.sort { $0.allocatedSize > $1.allocatedSize }
        node.children = children
        node.allocatedSize = allocated
        node.logicalSize = logical
        node.fileCount = files

        if stats.files - lastReportedFiles >= 2_000 {
            lastReportedFiles = stats.files
            progress?.report(files: stats.files, bytes: bytesSeen, path: path)
        }
    }

    private func record(file node: FileNode, info: stat) {
        var allocated = Int64(info.st_blocks) * 512
        if info.st_nlink > 1 {
            let key = InodeKey(device: info.st_dev, inode: info.st_ino)
            if !seenHardLinks.insert(key).inserted {
                allocated = 0
                node.isHardLinkDuplicate = true
                stats.hardLinkDuplicates += 1
            }
        }
        if info.st_flags & Self.datalessFlag != 0 {
            node.isCloudPlaceholder = true
            stats.cloudPlaceholders += 1
        }
        node.allocatedSize = allocated
        node.logicalSize = Int64(info.st_size)
        node.fileCount = 1
        stats.files += 1
        bytesSeen += allocated
    }
}
