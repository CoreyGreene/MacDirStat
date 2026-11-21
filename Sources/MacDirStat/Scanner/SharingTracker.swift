import Darwin
import Foundation

/// Tracks files that share disk blocks with other files, so we can say how much space deleting
/// something would *actually* free (its "reclaimable" size).
///
/// Two kinds of sharing:
/// - **Hard links:** one file, several names. Like `du`, on-disk size is counted once, charged to the
///   alphabetically-first name (stable across parallel scans). Deleting one name frees nothing.
/// - **APFS clones** (`cp -c`, Finder duplicate): separate files that share blocks until edited. Each
///   file's reclaimable size is its *private* bytes (blocks no other file uses).
///
/// When **every** member of a group is inside a folder, deleting that folder frees the shared space too,
/// so it's added once to the reclaimable size of the members' lowest common folder.
///
/// Limitation: an *edited* clone gets a new clone ID, so macOS gives no link back to the family it still
/// shares blocks with. If such a file sits outside a folder, that folder's reclaimable size can be a bit
/// optimistic.
final class SharingTracker: @unchecked Sendable {
    private struct Key: Hashable {
        let isHardLink: Bool
        let device: Int32
        let id: UInt64
    }

    private struct Group {
        var members: [FileNode] = []
        var expectedMembers: Int
        var sharedBytes: Int64
    }

    private let lock = NSLock()
    private var groups: [Key: Group] = [:]

    /// A name of a file whose link count is > 1. `privateBytes` is the file's reclaimable size as if it
    /// had a single name.
    func addHardLink(_ node: FileNode, device: Int32, inode: UInt64, linkCount: Int, privateBytes: Int64) {
        add(node, key: Key(isHardLink: true, device: device, id: inode), expected: linkCount, bytes: privateBytes)
    }

    /// A file whose clone family has more than one member. `sharedBytes` = on-disk minus private.
    func addClone(_ node: FileNode, device: Int32, cloneID: UInt64, familySize: Int, sharedBytes: Int64) {
        add(node, key: Key(isHardLink: false, device: device, id: cloneID), expected: familySize, bytes: sharedBytes)
    }

    private func add(_ node: FileNode, key: Key, expected: Int, bytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        groups[key, default: Group(expectedMembers: expected, sharedBytes: 0)].members.append(node)
        groups[key]!.sharedBytes = max(groups[key]!.sharedBytes, bytes)
    }

    /// Call once after scanning, before folder totals are added up.
    /// Returns the number of extra hard-link names.
    func resolve() -> Int {
        lock.lock(); defer { lock.unlock() }
        var duplicateNames = 0
        for (key, group) in groups {
            if key.isHardLink {
                for node in group.members { node.reclaimableSize = 0 }
                if group.members.count > 1 {
                    let canonical = group.members.min { $0.path < $1.path }!
                    for node in group.members where node !== canonical {
                        node.allocatedSize = 0
                        node.isHardLinkDuplicate = true
                        duplicateNames += 1
                    }
                }
            }
            let shared = SharingGroup(kind: key.isHardLink ? .hardLink : .clone, members: group.members,
                                      totalMembers: group.expectedMembers, sharedBytes: group.sharedBytes)
            for node in group.members {
                node.sharesBlocks = true
                node.sharingGroup = shared
            }
            if group.members.count >= group.expectedMembers, group.members.count > 1,
               let folder = Self.lowestCommonAncestor(group.members) {
                folder.reclaimableSize += group.sharedBytes
            }
        }
        return duplicateNames
    }

    static func lowestCommonAncestor(_ nodes: [FileNode]) -> FileNode? {
        guard let first = nodes.first else { return nil }
        let chain = first.lineage // root … first
        var indexByID: [ObjectIdentifier: Int] = [:]
        for (i, node) in chain.enumerated() { indexByID[node.id] = i }
        var deepest = chain.count - 1
        for node in nodes.dropFirst() {
            var current: FileNode? = node
            while let candidate = current, indexByID[candidate.id] == nil { current = candidate.parent }
            guard let common = current, let index = indexByID[common.id] else { return nil }
            deepest = min(deepest, index)
        }
        return chain[deepest]
    }
}

/// Files that share blocks, kept after the scan so the inspector can say who shares with whom.
/// Holds its members weakly: each member holds the group, and the tree owns the members.
final class SharingGroup: @unchecked Sendable {
    enum Kind { case clone, hardLink }

    let kind: Kind
    /// Members on disk, including any outside the scanned folder (clone family size or link count).
    let totalMembers: Int
    /// Clones: the blocks the copies share. Hard links: the file's size (stored once for every name).
    let sharedBytes: Int64
    private let references: [Reference]

    private struct Reference { weak var node: FileNode? }

    init(kind: Kind, members: [FileNode], totalMembers: Int, sharedBytes: Int64) {
        self.kind = kind
        self.references = members.map { Reference(node: $0) }
        self.totalMembers = max(totalMembers, members.count)
        self.sharedBytes = sharedBytes
    }

    /// Members found by the scan that still exist in memory, in path order.
    var members: [FileNode] { references.compactMap(\.node).sorted { $0.path < $1.path } }
}

/// APFS clone details. Reading a file's private size is costly when many threads do it at once, so the
/// fast scanner asks for the cheap attributes in bulk (clone ID, "may share blocks" flag, family size)
/// and only looks up private size when it can't be inferred:
/// - not flagged as sharing → private = on-disk size
/// - flagged, family of 2+ unedited clones → every block is shared → private = 0
/// - flagged, family of 1 (an edited clone, or the last unedited one) → look it up
/// The reference scanner asks for everything, for every file, so tests catch a wrong inference.
///
/// Two quirks where APFS reports private = 0 for blocks that aren't shared at all:
/// - **Transparently compressed** files (UF_COMPRESSED: most app bundles, system files, caches).
///   Unless they're flagged as sharing blocks, they're fully reclaimable.
/// - **Resource forks** (e.g. a classic custom folder `Icon\r`): private size only covers the data
///   fork, so bytes in other forks are added back.
/// Both were found by comparing against the reference scanner on real folders.
enum CloneAttributes {
    // Extended common attributes: requested in `forkattr` together with FSOPT_ATTR_CMN_EXTENDED.
    // Values come back in bit order.
    static let privateSize: UInt32 = 0x0000_0008 // ATTR_CMNEXT_PRIVATESIZE: bytes not shared with clones
    static let cloneID: UInt32 = 0x0000_0100 // ATTR_CMNEXT_CLONEID: same for unedited clones
    static let extFlags: UInt32 = 0x0000_0200 // ATTR_CMNEXT_EXT_FLAGS: bit 0 = may share blocks
    static let cloneRefCount: UInt32 = 0x0000_1000 // ATTR_CMNEXT_CLONE_REFCNT: members in the family

    static let bulkRequested = cloneID | extFlags | cloneRefCount // cheap
    static let detailRequested = privateSize // costly under parallel load; only when needed
    static let everything = privateSize | cloneID | extFlags | cloneRefCount

    static let extendedOption: UInt64 = 0x20 // FSOPT_ATTR_CMN_EXTENDED
    static let noFollowOption: UInt64 = 0x1 // FSOPT_NOFOLLOW
    private static let maySharBlocksFlag: UInt64 = 0x1 // EF_MAY_SHARE_BLOCKS

    struct Info {
        var privateBytes: Int64?
        var cloneID: UInt64 = 0
        var mayShareBlocks = false
        var familySize = 1
    }

    /// Parses extended attributes at `field` (they come after all file attributes), advancing it.
    static func parse(_ field: inout UnsafeMutableRawPointer, returned: UInt32) -> Info {
        var info = Info()
        if returned & privateSize != 0 { info.privateBytes = field.loadUnaligned(as: Int64.self); field += 8 }
        if returned & cloneID != 0 { info.cloneID = field.loadUnaligned(as: UInt64.self); field += 8 }
        if returned & extFlags != 0 {
            info.mayShareBlocks = field.loadUnaligned(as: UInt64.self) & maySharBlocksFlag != 0
            field += 8
        }
        if returned & cloneRefCount != 0 { info.familySize = Int(field.loadUnaligned(as: UInt32.self)); field += 4 }
        return info
    }

    static let compressedFlag: UInt32 = 0x20 // UF_COMPRESSED (st_flags / ATTR_CMN_FLAGS)
    static let fileDataAllocSize: UInt32 = 0x400 // ATTR_FILE_DATAALLOCSIZE: on-disk size of the data fork

    /// The bytes deleting this file would free (before any family-level sharing is added back).
    /// `dataForkOnDisk` is the data fork's allocated size; nil means "all of it".
    static func reclaimableBytes(onDisk: Int64, dataForkOnDisk: Int64?, bsdFlags: UInt32, info: Info) -> Int64 {
        if bsdFlags & compressedFlag != 0, !info.mayShareBlocks { return onDisk }
        guard let privateBytes = info.privateBytes else { return onDisk }
        let otherForks = max(0, onDisk - roundUp(dataForkOnDisk ?? onDisk))
        return min(onDisk, roundUp(privateBytes) + otherForks)
    }

    static func roundUp(_ bytes: Int64) -> Int64 { (bytes + 511) / 512 * 512 }

    /// Everything, for one path (reference scanner), plus the data fork's on-disk size.
    static func query(path: String) -> (info: Info, dataForkOnDisk: Int64?) {
        var dataFork: Int64?
        let info = query(requesting: everything, fileAttributes: fileDataAllocSize, dataFork: &dataFork) { request, buffer, size in
            getattrlist(path, &request, buffer, size, UInt32(extendedOption | noFollowOption))
        }
        return (info, dataFork)
    }

    /// Private size for `name` inside an open folder (fast scanner).
    static func details(directoryFD: Int32, name: String) -> Info {
        var unused: Int64?
        return query(requesting: detailRequested, fileAttributes: 0, dataFork: &unused) { request, buffer, size in
            getattrlistat(directoryFD, name, &request, buffer, size, UInt(extendedOption | noFollowOption))
        }
    }

    private static func query(requesting bits: UInt32, fileAttributes: UInt32, dataFork: inout Int64?,
                              _ call: (inout attrlist, UnsafeMutableRawPointer, Int) -> Int32) -> Info {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = 0x8000_0000 // ATTR_CMN_RETURNED_ATTRS
        request.fileattr = fileAttributes
        request.forkattr = bits
        let size = 128
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        guard call(&request, buffer, size) == 0 else { return Info() }
        let returned = (buffer + 4).loadUnaligned(as: attribute_set_t.self)
        var field = buffer + 4 + MemoryLayout<attribute_set_t>.size
        if returned.fileattr & fileDataAllocSize != 0 { dataFork = field.loadUnaligned(as: Int64.self); field += 8 }
        return parse(&field, returned: returned.forkattr)
    }
}

/// Files on a read-only volume (the sealed macOS system volume: /System, /usr, /bin…) can't be
/// deleted, so none of their space is reclaimable. APFS agrees: it reports private size 0 there.
enum ReadOnlyVolume {
    static func contains(_ path: String) -> Bool {
        var info = statfs()
        return statfs(path, &info) == 0 && info.f_flags & UInt32(MNT_RDONLY) != 0
    }

    /// Call after folder totals are computed.
    static func clearReclaimable(_ root: FileNode) {
        var stack = [root]
        while let node = stack.popLast() {
            node.reclaimableSize = 0
            stack.append(contentsOf: node.children)
        }
    }
}
