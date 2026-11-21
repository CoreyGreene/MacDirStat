import Foundation

/// What changed between two scans of the same folder.
///
/// A change deep down also shows up in every folder above it, so a flat list would repeat one change
/// many times. `highlights` lists only the top-most place each change happened:
/// - a folder that changed because of one child (≥ 80% of its change) is skipped in favor of that child
/// - a new or gone folder is listed once, not with everything inside it
/// - anything inside a listed item is skipped; `children(of:)` gives the breakdown for expanding a row
struct SnapshotDiff {
    enum Kind: Equatable {
        case grew, shrank
        /// Not in the earlier snapshot: new, or under the size threshold back then.
        case new
        /// Gone since the earlier snapshot.
        case gone
    }

    struct Change: Identifiable, Equatable {
        let path: String
        let isDirectory: Bool
        /// nil when the item wasn't in that snapshot.
        let before: Int64?
        let after: Int64?

        var id: String { path }
        var delta: Int64 { (after ?? 0) - (before ?? 0) }
        var kind: Kind {
            switch (before, after) {
            case (nil, _): .new
            case (_, nil): .gone
            default: delta >= 0 ? .grew : .shrank
            }
        }
        /// How big the change is relative to the item (0…1+), for coloring.
        var intensity: Double {
            let base = max(before ?? 0, after ?? 0)
            return base > 0 ? Double(abs(delta)) / Double(base) : 0
        }
    }

    let rootPath: String
    let measure: SizeMeasure
    /// Every change of at least `minimumChange`, by path.
    let changes: [String: Change]
    /// The folder as a whole.
    let total: Change?
    /// The top-most places things changed, biggest first.
    let highlights: [Change]
    private let childrenByParent: [String: [Change]]

    /// Share of a folder's change one child must account for to "explain" it.
    static let explainedShare = 0.8

    init(rootPath: String, before: [String: SnapshotEntry], after: [String: SnapshotEntry],
         measure: SizeMeasure = .onDisk, minimumChange: Int64 = 1_000_000) {
        self.rootPath = rootPath
        self.measure = measure

        func size(_ entry: SnapshotEntry) -> Int64 {
            switch measure {
            case .onDisk: entry.onDisk
            case .reclaimable: entry.reclaimable
            case .logical: entry.logical
            }
        }

        var changes: [String: Change] = [:]
        for path in Set(before.keys).union(after.keys) {
            let old = before[path], new = after[path]
            let change = Change(path: path, isDirectory: (old ?? new)!.isDirectory,
                                before: old.map(size), after: new.map(size))
            if abs(change.delta) >= minimumChange || path == rootPath { changes[path] = change }
        }
        self.changes = changes
        total = changes[rootPath]

        func biggestFirst(_ a: Change, _ b: Change) -> Bool {
            abs(a.delta) == abs(b.delta) ? a.path < b.path : abs(a.delta) > abs(b.delta)
        }
        var children: [String: [Change]] = [:]
        for change in changes.values where change.path != rootPath {
            children[(change.path as NSString).deletingLastPathComponent, default: []].append(change)
        }
        for key in children.keys { children[key]!.sort(by: biggestFirst) }
        childrenByParent = children

        // Candidates: changes not explained by a single child. New and gone items are their own place.
        var candidates = Set<String>()
        for change in changes.values where change.path != rootPath && change.delta != 0 {
            if change.kind == .new || change.kind == .gone || !change.isDirectory {
                candidates.insert(change.path)
                continue
            }
            let sameDirection = (children[change.path] ?? []).filter { ($0.delta > 0) == (change.delta > 0) }
            let largest = sameDirection.map { abs($0.delta) }.max() ?? 0
            if Double(largest) < Self.explainedShare * Double(abs(change.delta)) { candidates.insert(change.path) }
        }
        // Keep only the top-most candidates. (For a whole-disk scan the root is /System/Volumes/Data while
        // paths read /Users/…, so walk all the way up rather than stopping at the root's length.)
        let rootPath = rootPath
        func hasCandidateAncestor(_ path: String) -> Bool {
            var parent = (path as NSString).deletingLastPathComponent
            while parent != rootPath, parent != "/", !parent.isEmpty {
                if candidates.contains(parent) { return true }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return false
        }
        highlights = candidates.filter { !hasCandidateAncestor($0) }.compactMap { changes[$0] }.sorted(by: biggestFirst)
    }

    /// The changes directly inside `change` (for expanding a row), biggest first.
    func children(of change: Change) -> [Change] {
        childrenByParent[change.path] ?? []
    }

    /// The path relative to the compared folder, for display.
    func relativePath(_ path: String) -> String {
        guard path.hasPrefix(rootPath) else { return path }
        let rest = path.dropFirst(rootPath.count)
        return rest.hasPrefix("/") ? String(rest.dropFirst()) : String(rest)
    }
}

/// A comparison the app is showing: an earlier snapshot against the current scan (or another snapshot).
struct Comparison: Identifiable {
    let id = UUID()
    let baseline: ScanSnapshot
    /// nil when comparing against the current scan.
    let newer: ScanSnapshot?
    let diff: SnapshotDiff
    /// Changes matched to nodes of the current tree, for the treemap's Growth colors.
    let changeByNode: [ObjectIdentifier: SnapshotDiff.Change]

    /// For a tile: the change of the node itself or, failing that, of its nearest changed folder below the
    /// compared folder (the compared folder itself always "changed", so it's never borrowed from).
    func change(for node: FileNode) -> SnapshotDiff.Change? {
        changeAndSource(for: node)?.change
    }

    /// The change for a tile and whether it belongs to the node itself (rather than a folder above it).
    func changeAndSource(for node: FileNode) -> (change: SnapshotDiff.Change, own: Bool)? {
        var current: FileNode? = node
        while let candidate = current, candidate.parent != nil {
            if let change = changeByNode[candidate.id] { return (change, candidate === node) }
            current = candidate.parent
        }
        return nil
    }

    /// Builds a comparison against the tree `root`. `after` is the newer snapshot's entries, or the live
    /// scan's when `newer` is nil. For a live scan, items that dropped under the snapshot threshold are
    /// read from the tree, so they count as shrunk rather than gone.
    static func make(baseline: ScanSnapshot, newer: ScanSnapshot?, before: [String: SnapshotEntry],
                     after: [String: SnapshotEntry], root: FileNode, measure: SizeMeasure) -> Comparison {
        var after = after
        if newer == nil {
            for path in before.keys where after[path] == nil {
                if let node = TreeEditor.find(path, under: root) { after[path] = SnapshotEntry(node) }
            }
        }
        let diff = SnapshotDiff(rootPath: root.friendlyPath, before: before, after: after, measure: measure)
        let kept = Set(before.keys).union(after.keys)
        return Comparison(baseline: baseline, newer: newer, diff: diff, changeByNode: match(diff, in: root, keptPaths: kept))
    }

    /// Matches the diff's paths to nodes by walking the tree once, building paths as it goes. Folders the
    /// snapshots didn't keep (too small) can't contain anything that was kept, so they're skipped.
    static func match(_ diff: SnapshotDiff, in root: FileNode, keptPaths: Set<String>) -> [ObjectIdentifier: SnapshotDiff.Change] {
        // Real paths are built as we go; keys are the familiar form (/Users/…, not /System/Volumes/Data/Users/…).
        var result: [ObjectIdentifier: SnapshotDiff.Change] = [:]
        var stack: [(FileNode, String)] = [(root, root.path)]
        let firmlinks = Firmlinks.shared
        while let (node, realPath) = stack.popLast() {
            let key = node === root ? root.friendlyPath : firmlinks.displayPath(realPath)
            if let change = diff.changes[key] { result[node.id] = change }
            guard node.isDirectory, keptPaths.contains(key) || node === root else { continue }
            let prefix = realPath.hasSuffix("/") ? realPath : realPath + "/"
            for child in node.children { stack.append((child, prefix + child.name)) }
        }
        return result
    }
}
