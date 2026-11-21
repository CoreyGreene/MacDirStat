import Foundation
import Testing
@testable import MacDirStat

private func entry(_ onDisk: Int64, dir: Bool = true, reclaimable: Int64? = nil) -> SnapshotEntry {
    SnapshotEntry(isDirectory: dir, onDisk: onDisk, reclaimable: reclaimable ?? onDisk, logical: onDisk, files: 1, modified: 0)
}

private let MB: Int64 = 1_000_000

@Suite("Snapshot diff")
struct SnapshotDiffTests {
    // /r            100 → 121 MB
    //   a/           10 →  20 MB   (x accounts for 9.5 of the 10)
    //     x.bin       1 → 10.5 MB
    //   b/           10 →  15 MB   (five children grew 1 MB each: no single cause)
    //     b1…b5       1 →   2 MB
    //   c.bin             3 MB     new
    //   d.bin         5 →          gone
    //   e/           20 → 20.4 MB  (under 1 MB change: ignored)
    static let before: [String: SnapshotEntry] = {
        var map = ["/r": entry(100 * MB), "/r/a": entry(10 * MB), "/r/a/x.bin": entry(1 * MB, dir: false),
                   "/r/b": entry(10 * MB), "/r/d.bin": entry(5 * MB, dir: false), "/r/e": entry(20 * MB)]
        for i in 1...5 { map["/r/b/b\(i)"] = entry(1 * MB, dir: false) }
        return map
    }()
    static let after: [String: SnapshotEntry] = {
        var map = ["/r": entry(121 * MB), "/r/a": entry(20 * MB), "/r/a/x.bin": entry(10_500_000, dir: false),
                   "/r/b": entry(15 * MB), "/r/c.bin": entry(3 * MB, dir: false), "/r/e": entry(20_400_000)]
        for i in 1...5 { map["/r/b/b\(i)"] = entry(2 * MB, dir: false) }
        return map
    }()

    @Test("Highlights show the top-most place each change happened, biggest first")
    func highlights() throws {
        let diff = SnapshotDiff(rootPath: "/r", before: Self.before, after: Self.after)
        #expect(diff.total?.delta == 21 * MB)
        // a/ is explained by x.bin (95% of its growth), so x.bin is listed instead. b/ has no single cause,
        // so b/ is listed and its five files are its breakdown. b/ and d.bin tie at 5 MB: sorted by path.
        #expect(diff.highlights.map(\.path) == ["/r/a/x.bin", "/r/b", "/r/d.bin", "/r/c.bin"])
        let b = try #require(diff.changes["/r/b"])
        #expect(diff.children(of: b).map(\.path) == ["/r/b/b1", "/r/b/b2", "/r/b/b3", "/r/b/b4", "/r/b/b5"])
        #expect(diff.changes["/r/a"]?.delta == 10 * MB) // still known, e.g. for treemap colors
        #expect(diff.changes["/r/e"] == nil) // under 1 MB
    }

    @Test("A new folder is listed once, not with everything inside it")
    func newFolderOnce() throws {
        // run/ grew because two new test folders appeared, each with deep new contents.
        let before = ["/r": entry(10 * MB), "/r/run": entry(1 * MB)]
        var after = ["/r": entry(9_000 * MB), "/r/run": entry(8_991 * MB)]
        for test in ["t1", "t2"] {
            after["/r/run/\(test)"] = entry(4_495 * MB)
            after["/r/run/\(test)/game"] = entry(4_495 * MB)
            after["/r/run/\(test)/game/art"] = entry(3_000 * MB)
            after["/r/run/\(test)/game/models"] = entry(1_495 * MB)
        }
        let diff = SnapshotDiff(rootPath: "/r", before: before, after: after)
        #expect(diff.highlights.map(\.path) == ["/r/run"])
        let run = try #require(diff.changes["/r/run"])
        #expect(diff.children(of: run).map(\.path) == ["/r/run/t1", "/r/run/t2"])
        #expect(diff.children(of: run).allSatisfy { $0.kind == .new })
    }

    @Test("A chain of folders that grew because of one subfolder collapses to that subfolder")
    func chainCollapses() {
        let before = ["/r": entry(10 * MB), "/r/a": entry(5 * MB), "/r/a/b": entry(4 * MB), "/r/a/b/c": entry(3 * MB)]
        let after = ["/r": entry(110 * MB), "/r/a": entry(105 * MB), "/r/a/b": entry(104 * MB), "/r/a/b/c": entry(103 * MB)]
        #expect(SnapshotDiff(rootPath: "/r", before: before, after: after).highlights.map(\.path) == ["/r/a/b/c"])
    }

    @Test("Whole-disk scans: the root is /System/Volumes/Data but paths read /Users/…, /private/…")
    func wholeDiskPaths() throws {
        let root = "/System/Volumes/Data"
        let before = [root: entry(100 * MB), "/private": entry(10 * MB), "/private/var": entry(9 * MB),
                      "/private/var/db": entry(5 * MB), "/private/var/log": entry(2 * MB)]
        let after = [root: entry(118 * MB), "/private": entry(28 * MB), "/private/var": entry(27 * MB),
                     "/private/var/db": entry(18 * MB), "/private/var/log": entry(7 * MB)]
        let diff = SnapshotDiff(rootPath: root, before: before, after: after)
        // /private/var isn't explained by one child (db is 13 of 18 MB = 72%), so it's the place; db and log are
        // its breakdown, not separate rows.
        #expect(diff.highlights.map(\.path) == ["/private/var"])

        // Growth colors find nodes in a tree rooted at the Data volume.
        let dataRoot = FileNode(name: root, kind: .directory)
        TreeKeeper.shared.keep(dataRoot)
        var parent = dataRoot
        for name in ["private", "var", "db"] {
            let node = FileNode(name: name, kind: .directory)
            node.parent = parent
            parent.children = [node]
            parent = node
        }
        let byNode = Comparison.match(diff, in: dataRoot, keptPaths: Set(before.keys).union(after.keys))
        #expect(byNode[parent.id]?.path == "/private/var/db")
    }

    @Test("Kinds, intensity and relative paths")
    func kinds() throws {
        let diff = SnapshotDiff(rootPath: "/r", before: Self.before, after: Self.after)
        #expect(diff.changes["/r/c.bin"]?.kind == .new)
        #expect(diff.changes["/r/d.bin"]?.kind == .gone)
        #expect(diff.changes["/r/a"]?.kind == .grew)
        let x = try #require(diff.changes["/r/a/x.bin"])
        #expect(x.intensity > 0.9 && x.intensity < 0.91) // 9.5 of 10.5
        #expect(diff.relativePath("/r/a/x.bin") == "a/x.bin")
        #expect(diff.relativePath("/r") == "")
    }

    @Test("A shrinking folder explained by one shrinking child")
    func shrinking() {
        let before = ["/r": entry(50 * MB), "/r/cache": entry(40 * MB), "/r/cache/blob": entry(38 * MB, dir: false)]
        let after = ["/r": entry(12 * MB), "/r/cache": entry(2 * MB)]
        let diff = SnapshotDiff(rootPath: "/r", before: before, after: after)
        #expect(diff.highlights.map(\.path) == ["/r/cache/blob"])
        #expect(diff.highlights[0].kind == .gone)
    }

    @Test("The measure picks which size is compared")
    func measure() {
        let before = ["/r": entry(10 * MB), "/r/clones": entry(10 * MB, reclaimable: 2 * MB)]
        let after = ["/r": entry(30 * MB), "/r/clones": entry(30 * MB, reclaimable: 2_500_000)]
        #expect(SnapshotDiff(rootPath: "/r", before: before, after: after, measure: .onDisk)
            .changes["/r/clones"]?.delta == 20 * MB)
        #expect(SnapshotDiff(rootPath: "/r", before: before, after: after, measure: .reclaimable)
            .changes["/r/clones"] == nil) // +0.5 MB: clones barely cost anything
    }
}

@Suite("Comparing in the app")
@MainActor
struct ComparisonModelTests {
    private func store() throws -> (HistoryStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "macdirstat-history-\(UUID().uuidString)")
        let store = try HistoryStore(url: folder.appending(path: "history.sqlite"),
                                     thresholds: .init(minimumFolderBytes: 50_000, minimumFileBytes: 500_000, alwaysKeepDepth: 1))
        return (store, folder)
    }

    @Test("Before/after on real files: new, gone, shrank (not gone), and where it happened")
    func realBeforeAfter() async throws {
        let fixture = try Fixture()
        let (store, folder) = try store()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shrinker = fixture.root.appending(path: "nested/shrinker.bin")
        try Data(repeating: 7, count: 3_000_000).write(to: shrinker)

        let (before, beforeStats) = try DirectoryScanner().scan(path: fixture.root.path)
        let baseline = try store.save(root: before, stats: beforeStats, date: Date(timeIntervalSince1970: 1_000))

        // Changes: a new 3 MB file deep in nested/b, big.bin removed, shrinker cut to 100 KB.
        var bytes = Data(count: 3_000_000)
        bytes.withUnsafeMutableBytes { for i in 0..<$0.count { $0[i] = UInt8(truncatingIfNeeded: i &* 2_654_435_761 >> 13) } }
        try bytes.write(to: fixture.root.appending(path: "nested/b/grown.bin"))
        try FileManager.default.removeItem(atPath: fixture.path("big.bin"))
        let handle = try FileHandle(forWritingTo: shrinker)
        try handle.truncate(atOffset: 100_000)
        try handle.close()

        let (after, afterStats) = try DirectoryScanner().scan(path: fixture.root.path)
        let model = AppModel()
        model.historyStoreOverride = store
        // The fixture's big.bin has a clone, so deleting it frees nothing: it only shows up in on-disk sizes.
        let previous = model.measure
        model.measure = .onDisk
        defer { model.measure = previous }
        model.adopt(root: after, stats: afterStats)
        await model.compare(with: baseline)?.value

        let comparison = try #require(model.comparison)
        let diff = comparison.diff
        let byPath = Dictionary(uniqueKeysWithValues: diff.highlights.map { ($0.path, $0) })
        #expect(byPath[fixture.path("nested/b/grown.bin")]?.kind == .new)
        #expect(byPath[fixture.path("big.bin")]?.kind == .gone)
        // Under the 500 KB threshold now, but still there: read from the tree, so "shrank", not "gone".
        let shrunk = try #require(byPath[fixture.path("nested/shrinker.bin")])
        #expect(shrunk.kind == .shrank && (shrunk.after ?? 0) > 0)
        // nested/b grew only because of grown.bin, so it isn't listed separately.
        #expect(byPath[fixture.path("nested/b")] == nil)
        #expect(diff.total?.delta == after.allocatedSize - before.allocatedSize)

        // The UI switches to the Changes tab and Growth colors, and tiles get colors.
        #expect(model.sidebarTab == .changes && model.colorMode == .growth)
        let grown = try #require(TreeEditor.find(fixture.path("nested/b/grown.bin"), under: after))
        #expect(comparison.change(for: grown)?.kind == .new)
        let tiles = TileSet(root: after, size: CGSize(width: 600, height: 400), comparison: comparison)
        #expect(tiles.customColors?.count == tiles.tiles.count)

        model.endComparison()
        #expect(model.comparison == nil && model.colorMode == .type && model.sidebarTab == .files)
    }

    @Test("Two saved snapshots can be compared with each other")
    func snapshotToSnapshot() async throws {
        let fixture = try Fixture()
        let (store, folder) = try store()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (first, firstStats) = try DirectoryScanner().scan(path: fixture.root.path)
        let older = try store.save(root: first, stats: firstStats, date: Date(timeIntervalSince1970: 1_000))
        try Data(repeating: 1, count: 2_000_000).write(to: fixture.root.appending(path: "added.bin"))
        let (second, secondStats) = try DirectoryScanner().scan(path: fixture.root.path)
        let newer = try store.save(root: second, stats: secondStats, date: Date(timeIntervalSince1970: 2_000))

        let model = AppModel()
        model.historyStoreOverride = store
        model.adopt(root: second, stats: secondStats)
        await model.compare(with: older, newer: newer)?.value
        let comparison = try #require(model.comparison)
        #expect(comparison.newer?.id == newer.id)
        #expect(comparison.diff.highlights.first?.path == fixture.path("added.bin"))
    }
}
