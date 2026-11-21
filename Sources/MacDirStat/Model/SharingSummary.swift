import Foundation

/// What the inspector says about blocks a file or folder shares with other files.
struct SharingSummary {
    enum Kind {
        /// An APFS clone whose other copies the scan found (or knows exist outside it).
        case clone
        /// One of several names for the same file.
        case hardLink
        /// An edited clone: some blocks are shared, but macOS doesn't say with which file.
        case untraced
        /// A folder whose on-disk size counts shared blocks more than once, or blocks shared with copies outside it.
        case folder
    }

    let kind: Kind
    /// The other copies or names still in this scan, in path order.
    let others: [FileNode]
    /// Copies or names on disk that aren't in this scan.
    let outside: Int
    /// The bytes stored once but used by every member.
    let sharedBytes: Int64
    /// What deleting just this item frees.
    let freedAlone: Int64
    /// What deleting every copy or name frees, when they're all in this scan.
    let freedTogether: Int64?
    /// Hard links: the name the on-disk size is counted under, if it isn't this one.
    let countedUnder: FileNode?

    var copies: Int { others.count + outside + 1 }

    /// `root` is the scan's root: members that are no longer under it (moved out by a cleanup) are left out.
    static func of(_ node: FileNode, root: FileNode?, isReadOnly: (String) -> Bool = ReadOnlyVolume.contains) -> SharingSummary? {
        let difference = node.allocatedSize - node.reclaimableSize
        if node.isDirectory {
            guard difference >= 1_000_000 else { return nil }
            return SharingSummary(kind: .folder, others: [], outside: 0, sharedBytes: difference,
                                  freedAlone: node.reclaimableSize, freedTogether: nil, countedUnder: nil)
        }
        guard let group = node.sharingGroup else {
            // Partly shared with no group: an edited clone. (A read-only volume reports 0 reclaimable for everything.)
            guard difference > 0, node.kind == .file, !isReadOnly(node.path) else { return nil }
            return SharingSummary(kind: .untraced, others: [], outside: 0, sharedBytes: difference,
                                  freedAlone: node.reclaimableSize, freedTogether: nil, countedUnder: nil)
        }
        let inScan = group.members.filter { member in root.map { member.isDescendant(of: $0) } ?? true }
        let others = inScan.filter { $0 !== node }
        let outside = max(0, group.totalMembers - inScan.count - (inScan.contains { $0 === node } ? 0 : 1))
        switch group.kind {
        case .clone:
            let together = outside == 0 ? inScan.reduce(group.sharedBytes) { $0 + $1.reclaimableSize } : nil
            return SharingSummary(kind: .clone, others: others, outside: outside, sharedBytes: group.sharedBytes,
                                  freedAlone: node.reclaimableSize, freedTogether: together, countedUnder: nil)
        case .hardLink:
            let holder = inScan.first { !$0.isHardLinkDuplicate }
            return SharingSummary(kind: .hardLink, others: others, outside: outside, sharedBytes: group.sharedBytes,
                                  freedAlone: 0, freedTogether: outside == 0 ? group.sharedBytes : nil,
                                  countedUnder: holder === node ? nil : holder)
        }
    }
}
