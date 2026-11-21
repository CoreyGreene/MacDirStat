import Foundation
import Darwin

/// The Phase 1 scanner: single-threaded opendir/readdir/fstatat. Kept as a simple, obviously-correct
/// reference that tests and `--bench` compare the fast `DirectoryScanner` against.
///
/// Sizes are "on disk" (st_blocks * 512), the same number `du` reports:
/// - Hard links are counted once (like `du`).
/// - Symlinks are never followed.
/// - Other volumes (mounted disks inside the folder) are skipped.
/// - iCloud "dataless" placeholders are flagged; they use ~0 bytes locally.
final class POSIXScanner {

    /// st_flags bit for files whose contents live only in the cloud (SF_DATALESS).
    private static let datalessFlag: UInt32 = 0x4000_0000

    private let progress: ScanProgress?
    private var stats = ScanStats()
    private let sharing = SharingTracker()
    private var rootDevice: Int32 = 0

    init(progress: ScanProgress? = nil) {
        self.progress = progress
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
            root.reclaimableSize = root.allocatedSize
            root.modified = Int64(info.st_mtimespec.tv_sec)
            root.accessed = Int64(info.st_atimespec.tv_sec)
            stats.directories += 1
            try scanDirectory(root, path: path)
            stats.hardLinkDuplicates = sharing.resolve()
            DirectoryScanner.finalize(root)
        } else {
            root = FileNode(name: path, kind: .file)
            record(file: root, info: info, path: path)
        }

        if ReadOnlyVolume.contains(path) { ReadOnlyVolume.clearReclaimable(root) }
        stats.duration = Date().timeIntervalSince(start)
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
                child.reclaimableSize = child.allocatedSize
                child.modified = Int64(info.st_mtimespec.tv_sec)
                child.accessed = Int64(info.st_atimespec.tv_sec)
                stats.directories += 1
                children.append(child)
                subdirectories.append((child, childPath))
            } else {
                let child = FileNode(name: name, kind: type == S_IFLNK ? .symlink : .file)
                record(file: child, info: info, path: childPath)
                children.append(child)
            }
        }
        closedir(dir)

        for (child, childPath) in subdirectories {
            try scanDirectory(child, path: childPath)
        }

        // Totals are added up after the whole scan (and hard links resolved), in DirectoryScanner.finalize.
        for child in children { child.parent = node }
        node.children = children
    }

    private func record(file node: FileNode, info: stat, path: String) {
        let allocated = Int64(info.st_blocks) * 512
        // One extra getattrlist per file for clone details: slow, but independent of the bulk parser.
        let clone = CloneAttributes.query(path: path)
        let privateBytes = CloneAttributes.reclaimableBytes(onDisk: allocated, dataForkOnDisk: clone.dataForkOnDisk,
                                                            bsdFlags: info.st_flags, info: clone.info)
        node.reclaimableSize = privateBytes
        if info.st_nlink > 1 {
            sharing.addHardLink(node, device: info.st_dev, inode: info.st_ino, linkCount: Int(info.st_nlink),
                                privateBytes: privateBytes)
        } else if clone.info.familySize > 1 {
            sharing.addClone(node, device: info.st_dev, cloneID: clone.info.cloneID, familySize: clone.info.familySize,
                             sharedBytes: allocated - privateBytes)
        }
        if info.st_flags & Self.datalessFlag != 0 {
            node.isCloudPlaceholder = true
            stats.cloudPlaceholders += 1
        }
        node.allocatedSize = allocated
        node.logicalSize = Int64(info.st_size)
        node.modified = Int64(info.st_mtimespec.tv_sec)
        node.accessed = Int64(info.st_atimespec.tv_sec)
        node.fileCount = 1
        stats.files += 1
    }
}
