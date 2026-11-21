import Foundation

/// One file or folder in a scan. Built once by `DirectoryScanner`, then treated as read-only.
final class FileNode: Identifiable, Hashable, @unchecked Sendable {
    enum Kind { case file, directory, symlink }

    var name: String
    let kind: Kind
    weak var parent: FileNode?

    /// Children sorted largest first. Empty for files.
    var children: [FileNode] = []
    /// Bytes actually used on disk (st_blocks * 512), summed for folders. Matches `du`.
    var allocatedSize: Int64 = 0
    /// Bytes the file claims to be (st_size), summed for folders. Matches Finder's "size".
    var logicalSize: Int64 = 0
    /// Bytes deleting this would actually free: excludes blocks shared with clones or hard links
    /// elsewhere. See `SharingTracker`. Always ≤ `allocatedSize`.
    var reclaimableSize: Int64 = 0
    /// Number of files at or below this node.
    var fileCount: Int = 0
    /// Last modified / last accessed, in seconds since 1970 (this item only, not aggregated).
    var modified: Int64 = 0
    var accessed: Int64 = 0
    /// Newest modified time at or below this node (files: their own).
    var newestModified: Int64 = 0
    /// Newest "last used" (read or written) of any *file* at or below this node. A folder's own
    /// access time is ignored: listing a folder, which every scan does, updates it.
    var newestUsed: Int64 = 0

    /// When this was last read or written by anything (files), or the newest such time inside (folders).
    var lastUsed: Int64 { isDirectory ? max(newestUsed, modified) : max(accessed, modified) }

    var unreadable = false
    var isCloudPlaceholder = false
    var isHardLinkDuplicate = false
    /// Shares blocks with other files (APFS clone or hard link).
    var sharesBlocks = false
    /// The clone family or hard-link names this file belongs to, when the scan found them.
    var sharingGroup: SharingGroup?

    func size(_ measure: SizeMeasure) -> Int64 {
        switch measure {
        case .onDisk: allocatedSize
        case .reclaimable: reclaimableSize
        case .logical: logicalSize
        }
    }

    init(name: String, kind: Kind) {
        self.name = name
        self.kind = kind
    }

    var id: ObjectIdentifier { ObjectIdentifier(self) }
    static func == (lhs: FileNode, rhs: FileNode) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var isDirectory: Bool { kind == .directory }

    /// Full path. The root node's name is its full path.
    var path: String {
        guard let parent else { return name }
        let parentPath = parent.path
        return parentPath.hasSuffix("/") ? parentPath + name : parentPath + "/" + name
    }

    var displayName: String {
        guard parent == nil else { return name }
        if Firmlinks.isDataVolumeRoot(name) { return "Macintosh HD" }
        let last = (name as NSString).lastPathComponent
        return last.isEmpty ? name : last
    }

    /// The path as users know it: Data-volume paths shown at their firmlinked location (/Users/…).
    var friendlyPath: String { Firmlinks.shared.displayPath(path) }

    var fileExtension: String {
        isDirectory ? "" : (name as NSString).pathExtension.lowercased()
    }

    var category: FileCategory {
        switch kind {
        case .directory: return (name as NSString).pathExtension.lowercased() == "app" ? .application : .folder
        case .symlink: return .other
        case .file: return FileCategory.forExtension(fileExtension)
        }
    }

    /// Ancestors from the root down to (and including) this node.
    var lineage: [FileNode] {
        var chain: [FileNode] = []
        var current: FileNode? = self
        while let node = current { chain.append(node); current = node.parent }
        return chain.reversed()
    }

    func isDescendant(of other: FileNode) -> Bool {
        var current: FileNode? = self
        while let node = current {
            if node === other { return true }
            current = node.parent
        }
        return false
    }
}

/// How treemap blocks are colored.
enum ColorMode: String, CaseIterable, Identifiable {
    case type, growth, age, lastUsed
    var id: String { rawValue }
    var label: String {
        switch self {
        case .type: "Type"
        case .growth: "Growth"
        case .age: "Age"
        case .lastUsed: "Last Used"
        }
    }
    var explanation: String {
        switch self {
        case .type: "Colored by kind of file."
        case .growth: "How much each block grew or shrank since the compared scan."
        case .age: "When each file was last modified (for folders: the newest change inside)."
        case .lastUsed: "When each file was last read or written by anything: apps, but also backups and build tools."
        }
    }
}

extension SnapshotEntry {
    init(_ node: FileNode) {
        self.init(isDirectory: node.isDirectory, onDisk: node.allocatedSize, reclaimable: node.reclaimableSize,
                  logical: node.logicalSize, files: node.fileCount, modified: node.modified)
    }
}

/// Which size the list and treemap show.
enum SizeMeasure: String, CaseIterable, Identifiable {
    case reclaimable, onDisk, logical // Reclaimable first: it's the default and what cleanup decisions need

    var id: String { rawValue }

    var label: String {
        switch self {
        case .onDisk: "On Disk"
        case .reclaimable: "Reclaimable"
        case .logical: "File Size"
        }
    }

    var explanation: String {
        switch self {
        case .onDisk:
            "Space used on disk, the same number Finder's Get Info and `du` report. APFS clones are counted in full for every copy, so folders of copies look bigger than they really are."
        case .reclaimable:
            "Space you'd actually get back by deleting it. Clones and hard links are counted once, and blocks shared with copies elsewhere aren't counted."
        case .logical:
            "The size files report (like Finder's \"size\"). Can be larger than on-disk for compressed, sparse or iCloud-only files."
        }
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
