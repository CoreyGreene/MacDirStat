import Foundation

/// One file or folder in a scan. Built once by `DirectoryScanner`, then treated as read-only.
final class FileNode: Identifiable, Hashable, @unchecked Sendable {
    enum Kind { case file, directory, symlink }

    let name: String
    let kind: Kind
    weak var parent: FileNode?

    /// Children sorted largest first. Empty for files.
    var children: [FileNode] = []
    /// Bytes actually used on disk (st_blocks * 512), summed for folders. Matches `du`.
    var allocatedSize: Int64 = 0
    /// Bytes the file claims to be (st_size), summed for folders. Matches Finder's "size".
    var logicalSize: Int64 = 0
    /// Number of files at or below this node.
    var fileCount: Int = 0
    /// Last modified / last accessed, in seconds since 1970 (this item only, not aggregated).
    var modified: Int64 = 0
    var accessed: Int64 = 0

    var unreadable = false
    var isCloudPlaceholder = false
    var isHardLinkDuplicate = false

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
        parent == nil ? ((name as NSString).lastPathComponent.isEmpty ? name : (name as NSString).lastPathComponent) : name
    }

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

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
