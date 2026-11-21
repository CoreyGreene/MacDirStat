import Foundation
import Testing
@testable import Winderstat

/// Each test builds its own fixture, so tests can run in parallel.
@Suite("Scanner")
struct ScannerTests {
    @Test("Fast scanner matches the reference scanner node for node")
    func matchesReference() throws {
        let fixture = try Fixture()
        let (reference, refStats) = try POSIXScanner().scan(path: fixture.root.path)
        let (fast, fastStats) = try DirectoryScanner().scan(path: fixture.root.path)

        let diffs = differences(flatten(reference), flatten(fast))
        #expect(diffs.isEmpty, "\(diffs.count) nodes differ:\n\(diffs.joined(separator: "\n"))")
        #expect(fastStats.files == refStats.files)
        #expect(fastStats.directories == refStats.directories)
        #expect(fastStats.hardLinkDuplicates == refStats.hardLinkDuplicates)
    }

    @Test("Total matches du -sk", arguments: [1, 4, 0])
    func matchesDu(workers: Int) throws {
        let fixture = try Fixture()
        let count = workers == 0 ? ProcessInfo.processInfo.activeProcessorCount : workers
        let (root, _) = try DirectoryScanner(workerCount: count).scan(path: fixture.root.path)
        #expect(root.allocatedSize / 1024 == (try duKilobytes(fixture.root.path)))
    }

    @Test("Hard links are counted once")
    func hardLinks() throws {
        let fixture = try Fixture()
        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)
        let a = try #require(root.children.first { $0.name == "hardlink-a" })
        let b = try #require(root.children.first { $0.name == "hardlink-b" })
        #expect(stats.hardLinkDuplicates == 1)
        #expect(a.allocatedSize + b.allocatedSize >= 200_000)
        #expect(min(a.allocatedSize, b.allocatedSize) == 0)
        #expect(a.isHardLinkDuplicate != b.isHardLinkDuplicate)
    }

    @Test("Symlinks are recorded but never followed")
    func symlinks() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let loop = try #require(root.children.first { $0.name == "loop" })
        let link = try #require(root.children.first { $0.name == "link-to-big" })
        #expect(loop.kind == .symlink && loop.children.isEmpty)
        #expect(link.kind == .symlink && link.allocatedSize < 100_000)
    }

    @Test("Sparse files count only the blocks actually written")
    func sparse() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let sparse = try #require(root.children.first { $0.name == "sparse.bin" })
        #expect(sparse.logicalSize == 100_000_001)
        #expect(sparse.allocatedSize < 1_000_000)
    }

    @Test("Unreadable folders are flagged, not fatal")
    func unreadable() throws {
        let fixture = try Fixture()
        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)
        let locked = try #require(root.children.first { $0.name == "locked" })
        #expect(locked.unreadable)
        #expect(stats.unreadablePaths.contains(fixture.path("locked")))
    }

    @Test("Deep trees, big folders and unicode names come through intact")
    func structure() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let many = try #require(root.children.first { $0.name == "many" })
        #expect(many.children.count == Fixture.manyCount)
        #expect(many.fileCount == Fixture.manyCount)
        #expect(root.children.contains { $0.name == "café ☕ ünïcödé.txt" })

        var node = try #require(root.children.first { $0.name == "deep" })
        for level in 0..<Fixture.deepLevels {
            node = try #require(node.children.first { $0.name == "d\(level)" })
        }
        #expect(node.children.first?.name == "bottom.txt")
        #expect(node.children.first?.path == fixture.path("deep") + (0..<Fixture.deepLevels).map { "/d\($0)" }.joined() + "/bottom.txt")
    }

    @Test("Folder totals add up and children are sorted largest first")
    func totalsAndOrder() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        var stack = [root]
        while let node = stack.popLast() {
            guard node.isDirectory else { continue }
            let sizes = node.children.map(\.allocatedSize)
            #expect(sizes == sizes.sorted(by: >), "\(node.path) children not sorted")
            #expect(node.allocatedSize >= sizes.reduce(0, +))
            #expect(node.fileCount == node.children.reduce(0) { $0 + $1.fileCount })
            for child in node.children { #expect(child.parent === node) }
            stack.append(contentsOf: node.children)
        }
        let b = try #require(root.children.first { $0.name == "nested" }?.children.first)
        #expect(b.name == "b")
    }

    @Test("Modification dates are recorded")
    func dates() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let dated = try #require(root.children.first { $0.name == "dated.txt" })
        #expect(dated.modified == Fixture.datedTimestamp)
        #expect(root.children.first { $0.name == "big.bin" }!.modified > Fixture.datedTimestamp)
    }

    @Test("Cancelling stops the scan")
    func cancellation() throws {
        let fixture = try Fixture()
        let progress = ScanProgress()
        progress.cancel()
        #expect(throws: ScanError.self) {
            try DirectoryScanner(progress: progress).scan(path: fixture.root.path)
        }
    }

    @Test("Progress reports every file")
    func progressTotals() throws {
        let fixture = try Fixture()
        let progress = ScanProgress()
        let (root, stats) = try DirectoryScanner(progress: progress).scan(path: fixture.root.path)
        let snapshot = progress.snapshot()
        #expect(snapshot.files == stats.files)
        // Hard-linked files are left out of the running byte count (they're settled at the end).
        #expect(snapshot.bytes > 0 && snapshot.bytes <= root.allocatedSize)
    }

    @Test("Scanning a single file works")
    func singleFile() throws {
        let fixture = try Fixture()
        let (root, stats) = try DirectoryScanner().scan(path: fixture.path("big.bin"))
        #expect(root.kind == .file && stats.files == 1 && root.allocatedSize >= 1_000_000)
    }
}

@Suite("Treemap layout")
struct TreemapTests {
    @Test("Squarify fills the rectangle exactly, without overlaps")
    func squarifyFills() {
        let rect = CGRect(x: 10, y: 20, width: 640, height: 360)
        let raw: [Double] = [500, 300, 120, 80, 40, 30, 20, 9, 1]
        let scale = Double(rect.width * rect.height) / raw.reduce(0, +)
        let rects = TreemapLayout.squarify(raw.map { $0 * scale }, in: rect)

        #expect(rects.count == raw.count)
        let area = rects.reduce(0.0) { $0 + Double($1.width * $1.height) }
        #expect(abs(area - Double(rect.width * rect.height)) < 1)
        for (i, a) in rects.enumerated() {
            #expect(rect.insetBy(dx: -0.01, dy: -0.01).contains(a))
            for b in rects[(i + 1)...] {
                let overlap = a.intersection(b)
                #expect(overlap.isNull || overlap.width * overlap.height < 0.01)
            }
        }
    }

    @Test("Hit testing finds the deepest tile")
    func hitTesting() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let tiles = TileSet(root: root, size: CGSize(width: 800, height: 600))
        let big = try #require(root.children.first { $0.name == "big.bin" })
        let rect = try #require(tiles.rect(for: big))
        #expect(tiles.hit(CGPoint(x: rect.midX, y: rect.midY))?.node === big)
    }
}

/// Opt-in check against real folders:
///     WINDERSTAT_COMPARE="/Applications:~/Library" swift test --filter RealFolders
@Suite("Real folders", .enabled(if: ProcessInfo.processInfo.environment["WINDERSTAT_COMPARE"] != nil))
struct RealFolderTests {
    static let paths = (ProcessInfo.processInfo.environment["WINDERSTAT_COMPARE"] ?? "")
        .split(separator: ":").map { (String($0) as NSString).expandingTildeInPath }

    @Test("Fast scanner matches the reference on a real folder", arguments: paths)
    func compare(path: String) throws {
        let (reference, _) = try POSIXScanner().scan(path: path)
        let (fast, _) = try DirectoryScanner().scan(path: path)
        // Live folders change between the two scans. Compare only files whose modified time is the same
        // in both (unchanged); folder totals are sums of their files, so they'd just repeat the noise.
        let a = flatten(reference).filter { $0.value.kind != .directory }
        let b = flatten(fast).filter { $0.value.kind != .directory }
        // Also skip anything modified in the last 2 minutes: timestamps are whole seconds, so a file
        // being written right now can change size without its timestamp changing.
        let recent = Int64(Date().timeIntervalSince1970) - 120
        let stable = Set(a.keys).intersection(b.keys).filter {
            a[$0]!.modified == b[$0]!.modified && a[$0]!.modified < recent
        }
        let diffs = differences(a.filter { stable.contains($0.key) }, b.filter { stable.contains($0.key) })
        let churn = Set(a.keys).symmetricDifference(b.keys).count + (Set(a.keys).intersection(b.keys).count - stable.count)
        print("\(path): \(stable.count) unchanged files compared, \(churn) changed between scans (ignored)")
        #expect(diffs.isEmpty, "\(path): \(diffs.count) files differ:\n\(diffs.joined(separator: "\n"))")
    }
}
