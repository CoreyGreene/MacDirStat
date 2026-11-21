import Darwin
import Foundation
@testable import MacDirStat

/// Builds a throwaway folder full of the cases that trip up disk-usage tools.
///
///     root/
///       big.bin               1 MB of real data
///       clone.bin             APFS clone of big.bin (cp -c): shares its blocks
///       sparse.bin            100 MB logical, a few KB actually written
///       hardlink-a / -b       one 200 KB file, two names (counted once)
///       link-to-big           symlink → big.bin (not followed)
///       loop                  symlink → . (would recurse forever if followed)
///       dated.txt             modified time set to 2001-09-09
///       café ☕ ünïcödé.txt   non-ASCII name
///       empty/                empty folder
///       locked/secret.txt     folder with permissions 000 (unreadable)
///       deep/d0/d1/…/d59/     60 levels deep, a file at the bottom
///       many/                 5,000 small files (forces several getattrlistbulk batches)
///       nested/a/…, b/…       a few mid-sized files for sort-order checks
///       clones/orig.bin       800 KB
///       clones/copy.bin       clone of orig.bin (same family)
///       clones/edited.bin     clone of orig.bin, then 8 KB overwritten (own clone ID, mostly shared)
///       split/left/x.bin      400 KB
///       split/right/x-clone   clone of x.bin in a sibling folder
final class Fixture {
    let root: URL
    static let datedTimestamp: Int64 = 1_000_000_000 // 2001-09-09 01:46:40 UTC
    static let manyCount = 5_000
    static let deepLevels = 60

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "macdirstat-fixture-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        try write("big.bin", bytes: 1_000_000, seed: 1)

        // APFS clone (copy-on-write): both names report full size, but share blocks on disk.
        let cloneResult = copyfile(path("big.bin"), path("clone.bin"), nil, copyfile_flags_t(COPYFILE_CLONE))
        precondition(cloneResult == 0, "clone failed: \(String(cString: strerror(errno)))")

        // Sparse file: seek far past the end and write one byte.
        let fd = open(path("sparse.bin"), O_CREAT | O_WRONLY, 0o644)
        lseek(fd, 100_000_000, SEEK_SET)
        var byte: UInt8 = 1
        Darwin.write(fd, &byte, 1)
        close(fd)

        try write("hardlink-a", bytes: 200_000, seed: 2)
        precondition(link(path("hardlink-a"), path("hardlink-b")) == 0)

        try fm.createSymbolicLink(atPath: path("link-to-big"), withDestinationPath: "big.bin")
        try fm.createSymbolicLink(atPath: path("loop"), withDestinationPath: ".")

        try write("dated.txt", bytes: 10, seed: 3)
        var times = [timeval(tv_sec: Int(Self.datedTimestamp), tv_usec: 0),
                     timeval(tv_sec: Int(Self.datedTimestamp), tv_usec: 0)]
        precondition(utimes(path("dated.txt"), &times) == 0)

        try write("café ☕ ünïcödé.txt", bytes: 4_321, seed: 4)
        try fm.createDirectory(at: root.appending(path: "empty"), withIntermediateDirectories: false)

        try fm.createDirectory(at: root.appending(path: "locked"), withIntermediateDirectories: false)
        try write("locked/secret.txt", bytes: 5_000, seed: 5)
        chmod(path("locked"), 0o000)

        var deep = "deep"
        for level in 0..<Self.deepLevels { deep += "/d\(level)" }
        try fm.createDirectory(at: root.appending(path: deep), withIntermediateDirectories: true)
        try write(deep + "/bottom.txt", bytes: 777, seed: 6)

        try fm.createDirectory(at: root.appending(path: "many"), withIntermediateDirectories: false)
        for i in 0..<Self.manyCount { try write("many/file-\(i).txt", bytes: 100 + i % 50, seed: UInt8(i % 251)) }

        try fm.createDirectory(at: root.appending(path: "nested/a"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "nested/b"), withIntermediateDirectories: true)
        try write("nested/a/small.dat", bytes: 30_000, seed: 7)
        try write("nested/b/medium.dat", bytes: 300_000, seed: 8)
        try write("nested/b/large.dat", bytes: 600_000, seed: 9)

        try fm.createDirectory(at: root.appending(path: "clones"), withIntermediateDirectories: false)
        try write("clones/orig.bin", bytes: 800_000, seed: 10)
        try clone("clones/orig.bin", to: "clones/copy.bin")
        try clone("clones/orig.bin", to: "clones/edited.bin")
        let handle = try FileHandle(forWritingTo: root.appending(path: "clones/edited.bin"))
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(repeating: 0xAB, count: 8_192))
        try handle.close()

        try fm.createDirectory(at: root.appending(path: "split/left"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "split/right"), withIntermediateDirectories: true)
        try write("split/left/x.bin", bytes: 400_000, seed: 11)
        try clone("split/left/x.bin", to: "split/right/x-clone")
        sync()
    }

    private func clone(_ source: String, to destination: String) throws {
        guard copyfile(path(source), path(destination), nil, copyfile_flags_t(COPYFILE_CLONE)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func path(_ relative: String) -> String { root.appending(path: relative).path(percentEncoded: false) }

    /// Writes non-repeating bytes so APFS can't compress or dedupe them away.
    private func write(_ relative: String, bytes: Int, seed: UInt8) throws {
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { buffer in
            var state = UInt32(seed) &+ 2_463_534_242
            for i in 0..<bytes {
                state ^= state << 13; state ^= state >> 17; state ^= state << 5
                buffer[i] = UInt8(truncatingIfNeeded: state)
            }
        }
        try data.write(to: root.appending(path: relative))
    }

    deinit {
        chmod(path("locked"), 0o755)
        try? FileManager.default.removeItem(at: root)
    }
}

/// Flattens a scan into path → facts, for comparing two scans node by node.
struct NodeFacts: Equatable, CustomStringConvertible {
    let kind: FileNode.Kind
    let allocated: Int64
    let reclaimable: Int64
    let logical: Int64
    let modified: Int64
    let fileCount: Int
    let unreadable: Bool

    var description: String {
        "\(kind) alloc=\(allocated) reclaim=\(reclaimable) logical=\(logical) mtime=\(modified) files=\(fileCount)\(unreadable ? " UNREADABLE" : "")"
    }
}

func flatten(_ root: FileNode) -> [String: NodeFacts] {
    var result: [String: NodeFacts] = [:]
    var stack = [root]
    while let node = stack.popLast() {
        result[node.path] = NodeFacts(kind: node.kind, allocated: node.allocatedSize, reclaimable: node.reclaimableSize, logical: node.logicalSize,
                                      modified: node.modified, fileCount: node.fileCount, unreadable: node.unreadable)
        stack.append(contentsOf: node.children)
    }
    return result
}

/// Human-readable list of differences (empty when the scans agree), capped for readable failures.
func differences(_ a: [String: NodeFacts], _ b: [String: NodeFacts], limit: Int = 20) -> [String] {
    var out: [String] = []
    for path in Set(a.keys).union(b.keys).sorted() where a[path] != b[path] {
        out.append("\(path)\n    reference: \(a[path].map(String.init(describing:)) ?? "missing")\n    fast:      \(b[path].map(String.init(describing:)) ?? "missing")")
        if out.count == limit { out.append("…"); break }
    }
    return out
}

func duKilobytes(_ path: String) throws -> Int64 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
    process.arguments = ["-sk", path]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return Int64(output.split(separator: "\t").first ?? "") ?? -1
}
