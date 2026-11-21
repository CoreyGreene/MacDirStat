import Foundation
import Darwin

/// The fast scanner. Same results as `POSIXScanner`, built differently:
///
/// - **`getattrlistbulk`** reads a whole batch of directory entries *with* their attributes in one
///   system call, instead of `readdir` plus one `fstatat` per file.
/// - **Parallel:** a pool of worker threads pulls folders from a shared queue. Each worker owns the
///   folders it scans, so the tree is built without locks; only hard-link bookkeeping is shared.
/// - Sizes, totals and sorting are done in one pass after all workers finish.
///
/// Size rules (match `du`): on-disk size = allocated bytes rounded up to 512; hard links counted once
/// (see `SharingTracker`, which also works out reclaimable size for APFS clones);
/// symlinks never followed; other volumes and automount triggers skipped; iCloud placeholders flagged.
final class DirectoryScanner {
    private let progress: ScanProgress?
    private let workerCount: Int

    init(progress: ScanProgress? = nil, workerCount: Int = ProcessInfo.processInfo.activeProcessorCount) {
        self.progress = progress
        self.workerCount = max(1, workerCount)
    }

    /// Runs a scan off the main thread and returns when it's done.
    static func scanInBackground(path: String, progress: ScanProgress) async throws -> (FileNode, ScanStats) {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                do {
                    continuation.resume(returning: try DirectoryScanner(progress: progress).scan(path: path))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            thread.stackSize = 64 << 20 // the final totals pass recurses once per folder level
            thread.qualityOfService = .userInitiated
            thread.name = "MacDirStat scan coordinator"
            thread.start()
        }
    }

    func scan(path rawPath: String) throws -> (FileNode, ScanStats) {
        let start = Date()
        let path = (rawPath as NSString).standardizingPath
        var info = stat()
        guard lstat(path, &info) == 0 else { throw ScanError.cannotRead(path, errno) }

        var stats = ScanStats()
        let root: FileNode

        if (info.st_mode & S_IFMT) == S_IFDIR {
            root = FileNode(name: path, kind: .directory)
            root.allocatedSize = Int64(info.st_blocks) * 512
            root.reclaimableSize = root.allocatedSize
            root.modified = Int64(info.st_mtimespec.tv_sec)
            root.accessed = Int64(info.st_atimespec.tv_sec)
            stats.directories = 1

            let shared = SharedState(rootDevice: info.st_dev, progress: progress)
            shared.queue.push([(root, path)])
            stats.merge(runWorkers(shared))
            if progress?.isCancelled == true { throw ScanError.cancelled }
            stats.hardLinkDuplicates = shared.sharing.resolve()
            Self.finalize(root)
        } else {
            // A single file: nothing to parallelize.
            root = FileNode(name: path, kind: (info.st_mode & S_IFMT) == S_IFLNK ? .symlink : .file)
            root.allocatedSize = Int64(info.st_blocks) * 512
            let clone = CloneAttributes.query(path: path)
            root.reclaimableSize = CloneAttributes.reclaimableBytes(onDisk: root.allocatedSize,
                                                                    dataForkOnDisk: clone.dataForkOnDisk,
                                                                    bsdFlags: info.st_flags, info: clone.info)
            root.logicalSize = Int64(info.st_size)
            root.modified = Int64(info.st_mtimespec.tv_sec)
            root.accessed = Int64(info.st_atimespec.tv_sec)
            root.newestModified = root.modified
            root.newestUsed = max(root.accessed, root.modified)
            root.fileCount = 1
            stats.files = 1
        }

        if ReadOnlyVolume.contains(path) { ReadOnlyVolume.clearReclaimable(root) }
        stats.duration = Date().timeIntervalSince(start)
        return (root, stats)
    }

    // MARK: - Workers

    private func runWorkers(_ shared: SharedState) -> ScanStats {
        let group = DispatchGroup()
        let resultsLock = NSLock()
        var combined = ScanStats()

        for index in 0..<workerCount {
            group.enter()
            let thread = Thread {
                var worker = Worker(shared: shared)
                worker.run()
                resultsLock.lock()
                combined.merge(worker.stats)
                resultsLock.unlock()
                group.leave()
            }
            thread.stackSize = 1 << 20
            thread.qualityOfService = .userInitiated
            thread.name = "MacDirStat scanner \(index)"
            thread.start()
        }
        group.wait()
        return combined
    }

    /// Bottom-up pass: folder totals = own size + children; children sorted largest first.
    /// Before this runs, a folder's `reclaimableSize` holds its own blocks plus any shared space
    /// `SharingTracker` assigned to it.
    static func finalize(_ node: FileNode) {
        guard node.isDirectory else { return }
        var allocated = node.allocatedSize // the folder entry's own blocks
        var reclaimable = node.reclaimableSize
        var logical: Int64 = 0
        var files = 0
        var newestModified = node.modified
        var newestUsed: Int64 = 0
        for child in node.children {
            if !child.isDirectory {
                child.newestModified = child.modified
                child.newestUsed = max(child.accessed, child.modified)
            }
            finalize(child)
            allocated += child.allocatedSize
            reclaimable += child.reclaimableSize
            logical += child.logicalSize
            files += child.fileCount
            newestModified = max(newestModified, child.newestModified)
            newestUsed = max(newestUsed, child.newestUsed)
        }
        node.newestModified = newestModified
        node.newestUsed = newestUsed
        node.children.sort { $0.allocatedSize > $1.allocatedSize }
        node.allocatedSize = allocated
        node.reclaimableSize = min(reclaimable, allocated)
        node.logicalSize = logical
        node.fileCount = files
    }
}

// MARK: - Shared state

private final class SharedState: @unchecked Sendable {
    let rootDevice: Int32
    let progress: ScanProgress?
    let queue = WorkQueue()
    let sharing = SharingTracker()

    init(rootDevice: Int32, progress: ScanProgress?) {
        self.rootDevice = rootDevice
        self.progress = progress
    }
}

/// A stack of folders still to scan. `pop` blocks until work arrives or everything is finished.
private final class WorkQueue: @unchecked Sendable {
    typealias Item = (node: FileNode, path: String)

    private let condition = NSCondition()
    private var stack: [Item] = []
    private var outstanding = 0 // pushed but not yet finished
    private var stopped = false

    func push(_ items: [Item]) {
        guard !items.isEmpty else { return }
        condition.lock()
        stack.append(contentsOf: items)
        outstanding += items.count
        condition.broadcast()
        condition.unlock()
    }

    func pop() -> Item? {
        condition.lock(); defer { condition.unlock() }
        while stack.isEmpty, outstanding > 0, !stopped { condition.wait() }
        if stopped || stack.isEmpty { return nil }
        return stack.removeLast() // LIFO: depth-first keeps the queue small
    }

    /// Call after pushing an item's subfolders, so `outstanding` never hits zero early.
    func finish() {
        condition.lock()
        outstanding -= 1
        if outstanding == 0 { condition.broadcast() }
        condition.unlock()
    }

    func stop() {
        condition.lock()
        stopped = true
        condition.broadcast()
        condition.unlock()
    }
}

// MARK: - getattrlistbulk

/// Attribute bits from <sys/attr.h>, spelled out so their types are unambiguous in Swift.
private enum Attr {
    static let cmnName: UInt32 = 0x0000_0001
    static let cmnDevID: UInt32 = 0x0000_0002
    static let cmnObjType: UInt32 = 0x0000_0008
    static let cmnModTime: UInt32 = 0x0000_0400
    static let cmnAccTime: UInt32 = 0x0000_1000
    static let cmnFlags: UInt32 = 0x0004_0000
    static let cmnFileID: UInt32 = 0x0200_0000
    static let cmnError: UInt32 = 0x2000_0000
    static let cmnReturnedAttrs: UInt32 = 0x8000_0000

    static let dirMountStatus: UInt32 = 0x0000_0004
    static let dirAllocSize: UInt32 = 0x0000_0008

    static let fileLinkCount: UInt32 = 0x0000_0001
    static let fileAllocSize: UInt32 = 0x0000_0004
    static let fileDataLength: UInt32 = 0x0000_0200
    static let fileDataAllocSize: UInt32 = 0x0000_0400

    static let mountPoint: UInt32 = 0x1 // DIR_MNTSTATUS_MNTPOINT
    static let mountTrigger: UInt32 = 0x2 // DIR_MNTSTATUS_TRIGGER (automount, e.g. /net)

    static let typeRegular: UInt32 = 1 // VREG
    static let typeDirectory: UInt32 = 2 // VDIR
    static let typeSymlink: UInt32 = 5 // VLNK

    static let datalessFlag: UInt32 = 0x4000_0000 // SF_DATALESS: contents live in iCloud
}

private struct Worker {
    let shared: SharedState
    var stats = ScanStats()

    private var pendingFiles = 0
    private var pendingBytes: Int64 = 0
    private static let bufferSize = 256 * 1024
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: Worker.bufferSize, alignment: 16)

    init(shared: SharedState) {
        self.shared = shared
    }

    mutating func run() {
        defer { buffer.deallocate() }
        while let item = shared.queue.pop() {
            if shared.progress?.isCancelled == true {
                shared.queue.stop()
                break
            }
            let subfolders = scanDirectory(item.node, path: item.path)
            shared.queue.push(subfolders)
            shared.queue.finish()
        }
        flushProgress(path: "")
    }

    private mutating func flushProgress(path: String) {
        guard pendingFiles > 0 || pendingBytes > 0 else { return }
        shared.progress?.add(files: pendingFiles, bytes: pendingBytes, path: path)
        pendingFiles = 0
        pendingBytes = 0
    }

    /// Reads one folder, creates its child nodes, and returns the subfolders still to scan.
    private mutating func scanDirectory(_ node: FileNode, path: String) -> [WorkQueue.Item] {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            node.unreadable = true
            stats.unreadablePaths.append(path)
            return []
        }
        defer { close(fd) }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = Attr.cmnReturnedAttrs | Attr.cmnError | Attr.cmnName | Attr.cmnDevID | Attr.cmnObjType
            | Attr.cmnModTime | Attr.cmnAccTime | Attr.cmnFlags | Attr.cmnFileID
        request.dirattr = Attr.dirMountStatus | Attr.dirAllocSize
        request.fileattr = Attr.fileLinkCount | Attr.fileAllocSize | Attr.fileDataLength | Attr.fileDataAllocSize
        request.forkattr = CloneAttributes.bulkRequested // extended attrs ride in the fork slot (see options below)

        let prefix = path.hasSuffix("/") ? path : path + "/"
        var subfolders: [WorkQueue.Item] = []

        while true {
            let count = getattrlistbulk(fd, &request, buffer, Worker.bufferSize, CloneAttributes.extendedOption)
            if count < 0 {
                if errno == EINTR { continue }
                // Partial read: keep what we got, flag the folder.
                node.unreadable = true
                stats.unreadablePaths.append(path)
                break
            }
            if count == 0 { break }

            var entry = buffer
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                defer { entry += length }
                if let item = parseEntry(entry, into: node, pathPrefix: prefix, directoryFD: fd) {
                    subfolders.append(item)
                }
            }
        }

        if pendingFiles >= 2_000 { flushProgress(path: path) }
        return subfolders
    }

    /// Entry layout (each attribute present only if its bit is set in `returned`):
    /// length · returned attrs · error · name · devid · objtype · modtime · acctime · flags · fileid ·
    /// [dir] mountstatus · allocsize · [file] linkcount · allocsize · datalength · dataallocsize ·
    /// cloneid · extflags · clonerefcnt
    private mutating func parseEntry(_ entry: UnsafeMutableRawPointer, into parent: FileNode,
                                     pathPrefix: String, directoryFD: Int32) -> WorkQueue.Item? {
        var field = entry + MemoryLayout<UInt32>.size
        let returned = field.loadUnaligned(as: attribute_set_t.self)
        field += MemoryLayout<attribute_set_t>.size
        let common = returned.commonattr

        if common & Attr.cmnError != 0 {
            let error = field.loadUnaligned(as: UInt32.self)
            field += 4
            if error != 0 { return nil } // couldn't read this entry's attributes
        }

        guard common & Attr.cmnName != 0 else { return nil }
        let nameRef = field.loadUnaligned(as: attrreference_t.self)
        let name = String(cString: (field + Int(nameRef.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
        field += MemoryLayout<attrreference_t>.size

        var device: Int32 = 0
        if common & Attr.cmnDevID != 0 { device = field.loadUnaligned(as: Int32.self); field += 4 }
        var type: UInt32 = 0
        if common & Attr.cmnObjType != 0 { type = field.loadUnaligned(as: UInt32.self); field += 4 }
        var modified: Int64 = 0
        if common & Attr.cmnModTime != 0 {
            modified = Int64(field.loadUnaligned(as: timespec.self).tv_sec)
            field += MemoryLayout<timespec>.size
        }
        var accessed: Int64 = 0
        if common & Attr.cmnAccTime != 0 {
            accessed = Int64(field.loadUnaligned(as: timespec.self).tv_sec)
            field += MemoryLayout<timespec>.size
        }
        var flags: UInt32 = 0
        if common & Attr.cmnFlags != 0 { flags = field.loadUnaligned(as: UInt32.self); field += 4 }
        var fileID: UInt64 = 0
        if common & Attr.cmnFileID != 0 { fileID = field.loadUnaligned(as: UInt64.self); field += 8 }

        if type == Attr.typeDirectory {
            var mountStatus: UInt32 = 0
            if returned.dirattr & Attr.dirMountStatus != 0 { mountStatus = field.loadUnaligned(as: UInt32.self); field += 4 }
            var allocated: Int64 = 0
            if returned.dirattr & Attr.dirAllocSize != 0 { allocated = field.loadUnaligned(as: Int64.self); field += 8 }

            if device != shared.rootDevice || mountStatus & (Attr.mountPoint | Attr.mountTrigger) != 0 {
                stats.otherVolumesSkipped += 1
                return nil
            }
            let child = FileNode(name: name, kind: .directory)
            child.parent = parent
            child.allocatedSize = Self.roundUpToBlock(allocated)
            child.reclaimableSize = child.allocatedSize
            child.modified = modified
            child.accessed = accessed
            parent.children.append(child)
            stats.directories += 1
            pendingBytes += child.allocatedSize
            return (child, pathPrefix + name)
        }

        var linkCount: UInt32 = 1
        if returned.fileattr & Attr.fileLinkCount != 0 { linkCount = field.loadUnaligned(as: UInt32.self); field += 4 }
        var allocated: Int64 = 0
        if returned.fileattr & Attr.fileAllocSize != 0 { allocated = field.loadUnaligned(as: Int64.self); field += 8 }
        var logical: Int64 = 0
        if returned.fileattr & Attr.fileDataLength != 0 { logical = field.loadUnaligned(as: Int64.self); field += 8 }
        var dataForkOnDisk: Int64?
        if returned.fileattr & Attr.fileDataAllocSize != 0 { dataForkOnDisk = field.loadUnaligned(as: Int64.self); field += 8 }
        var clone = CloneAttributes.parse(&field, returned: returned.forkattr)
        if clone.mayShareBlocks {
            clone.privateBytes = clone.familySize > 1
                ? 0 // unedited clone: all of its blocks are shared with the family
                : CloneAttributes.details(directoryFD: directoryFD, name: name).privateBytes
        }

        let child = FileNode(name: name, kind: type == Attr.typeSymlink ? .symlink : .file)
        child.parent = parent
        let onDisk = Self.roundUpToBlock(allocated)
        let privateBytes = CloneAttributes.reclaimableBytes(onDisk: onDisk, dataForkOnDisk: dataForkOnDisk,
                                                            bsdFlags: flags, info: clone)
        child.reclaimableSize = privateBytes
        if linkCount > 1 {
            shared.sharing.addHardLink(child, device: device, inode: fileID, linkCount: Int(linkCount), privateBytes: privateBytes)
        } else if clone.familySize > 1 {
            shared.sharing.addClone(child, device: device, cloneID: clone.cloneID, familySize: clone.familySize,
                                    sharedBytes: onDisk - privateBytes)
        }
        if flags & Attr.datalessFlag != 0 {
            child.isCloudPlaceholder = true
            stats.cloudPlaceholders += 1
        }
        child.allocatedSize = onDisk
        child.logicalSize = logical
        child.modified = modified
        child.accessed = accessed
        child.fileCount = 1
        parent.children.append(child)
        stats.files += 1
        pendingFiles += 1
        pendingBytes += linkCount > 1 ? 0 : onDisk // hard links: counted at the end, once
        return nil
    }

    /// `stat` reports allocation in 512-byte blocks, rounded up; do the same so totals match `du`.
    private static func roundUpToBlock(_ bytes: Int64) -> Int64 {
        (bytes + 511) / 512 * 512
    }
}
