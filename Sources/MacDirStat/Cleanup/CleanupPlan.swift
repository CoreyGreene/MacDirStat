import Foundation

/// What the confirmation sheet shows: the items that will move to the Trash, their warnings, the ones
/// that won't (and why), and how much space emptying the Trash would actually free.
struct CleanupPlan: Identifiable {
    struct Item: Identifiable {
        let node: FileNode
        let warnings: [String]
        var id: ObjectIdentifier { node.id }
    }

    struct Blocked: Identifiable {
        let node: FileNode
        let reason: String
        var id: ObjectIdentifier { node.id }
    }

    let id = UUID()
    let items: [Item]
    let blocked: [Blocked]

    /// The selected nodes that aren't inside another selected node.
    static func topLevel(_ nodes: [FileNode]) -> [FileNode] {
        var unique: [FileNode] = []
        for node in nodes where !unique.contains(where: { $0 === node }) {
            let coveredByAnother = nodes.contains { other in other !== node && node.isDescendant(of: other) }
            if !coveredByAnother { unique.append(node) }
        }
        return unique
    }

    var onDisk: Int64 { items.reduce(0) { $0 + $1.node.allocatedSize } }
    /// What emptying the Trash would free. A lower bound: clones shared only *between* the selected items
    /// aren't added back.
    var reclaimable: Int64 { items.reduce(0) { $0 + $1.node.reclaimableSize } }
    var fileCount: Int { items.reduce(0) { $0 + $1.node.fileCount } }
    var hasWarnings: Bool { items.contains { !$0.warnings.isEmpty } }

    /// Builds a plan from a selection. Items inside other selected items are dropped (they go with
    /// their folder).
    static func make(for nodes: [FileNode], scanRoot: FileNode?, policy: DeletionPolicy = DeletionPolicy()) -> CleanupPlan {
        let unique = topLevel(nodes)
        var items: [Item] = []
        var blocked: [Blocked] = []
        for node in unique {
            let verdict = policy.evaluate(node, scanRoot: scanRoot)
            if let reason = verdict.blockedReason {
                blocked.append(Blocked(node: node, reason: reason))
            } else {
                items.append(Item(node: node, warnings: verdict.warnings))
            }
        }
        return CleanupPlan(items: items, blocked: blocked)
    }
}

/// Moves nodes around the scanned tree after a file operation, keeping every folder's totals right
/// without a rescan.
enum TreeEditor {
    struct Sizes {
        var allocated: Int64
        var reclaimable: Int64
        var logical: Int64
        var files: Int
        var name: String

        init(of node: FileNode) {
            name = node.name
            allocated = node.allocatedSize
            reclaimable = node.reclaimableSize
            logical = node.logicalSize
            files = node.fileCount
        }

        static prefix func - (sizes: Sizes) -> Sizes {
            var negated = sizes
            negated.allocated = -sizes.allocated
            negated.reclaimable = -sizes.reclaimable
            negated.logical = -sizes.logical
            negated.files = -sizes.files
            return negated
        }
    }

    /// Removes `node` from its folder and subtracts its sizes from every ancestor.
    static func detach(_ node: FileNode) {
        guard let parent = node.parent else { return }
        parent.children.removeAll { $0 === node }
        adjust(startingAt: parent, by: -Sizes(of: node))
        node.parent = nil
    }

    /// Puts `node` into `folder` (under a new name, if given) and adds its sizes to every ancestor.
    static func attach(_ node: FileNode, to folder: FileNode, as name: String? = nil) {
        if let name { node.name = name }
        node.parent = folder
        folder.children.append(node)
        adjust(startingAt: folder, by: Sizes(of: node))
    }

    private static func adjust(startingAt start: FileNode, by delta: Sizes) {
        var current: FileNode? = start
        while let folder = current {
            folder.allocatedSize = max(0, folder.allocatedSize + delta.allocated)
            folder.reclaimableSize = min(folder.allocatedSize, max(0, folder.reclaimableSize + delta.reclaimable))
            folder.logicalSize = max(0, folder.logicalSize + delta.logical)
            folder.fileCount = max(0, folder.fileCount + delta.files)
            folder.children.sort { $0.allocatedSize > $1.allocatedSize }
            current = folder.parent
        }
    }

    /// True if anything at or below `node` shares blocks with other files (clones, hard links).
    /// Removing such items changes other files' reclaimable sizes in ways only a rescan can measure.
    static func involvesSharedBlocks(_ node: FileNode) -> Bool {
        var stack = [node]
        while let current = stack.popLast() {
            if current.sharesBlocks || current.isHardLinkDuplicate { return true }
            stack.append(contentsOf: current.children)
        }
        return false
    }

    /// Finds the node for `path` under `root`, accepting both the familiar path (/Users/…) and the
    /// Data-volume path (/System/Volumes/Data/Users/…).
    static func find(_ path: String, under root: FileNode) -> FileNode? {
        let rootPath = root.path
        for candidate in [path, DiskLayout.dataVolumePath + path] {
            let standardized = (candidate as NSString).standardizingPath
            if standardized == rootPath { return root }
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            guard standardized.hasPrefix(prefix) else { continue }
            var node = root
            var found = true
            for component in standardized.dropFirst(prefix.count).split(separator: "/") {
                guard let next = node.children.first(where: { $0.name == component }) else { found = false; break }
                node = next
            }
            if found { return node }
        }
        return nil
    }
}
