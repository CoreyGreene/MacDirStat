import Darwin
import Foundation
import Testing
@testable import MacDirStat

/// Sets a path's access and modified times (seconds since 1970).
private func setTimes(_ path: String, accessed: Int64, modified: Int64) {
    var times = [timeval(tv_sec: Int(accessed), tv_usec: 0), timeval(tv_sec: Int(modified), tv_usec: 0)]
    precondition(utimes(path, &times) == 0, "utimes failed for \(path)")
}

private func accessTime(_ path: String) -> Int64 {
    var info = stat()
    lstat(path, &info)
    return Int64(info.st_atimespec.tv_sec)
}

private let year2018: Int64 = 1_520_000_000
private let year2019: Int64 = 1_550_000_000

@Suite("Age and Last Used")
struct LensTests {
    @Test("Scanning never changes access times (either scanner)")
    func scanLeavesAccessTimes() throws {
        let fixture = try Fixture()
        let file = fixture.path("nested/b/large.dat")
        setTimes(file, accessed: year2018, modified: year2018)
        _ = try DirectoryScanner().scan(path: fixture.root.path)
        _ = try POSIXScanner().scan(path: fixture.root.path)
        #expect(accessTime(file) == year2018)
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        #expect(TreeEditor.find(file, under: root)?.accessed == year2018)
    }

    @Test("Folders take the newest time of the files inside, ignoring their own access time")
    func folderAggregation() throws {
        let fixture = try Fixture()
        for path in ["nested/a/small.dat", "nested/b/medium.dat", "nested/b/large.dat"] {
            setTimes(fixture.path(path), accessed: year2018, modified: year2018)
        }
        setTimes(fixture.path("nested/a/small.dat"), accessed: year2019, modified: year2018)
        for folder in ["nested/a", "nested/b", "nested"] {
            setTimes(fixture.path(folder), accessed: year2018, modified: year2018)
        }
        // Listing a folder (as every scan does) updates its own access time, though not always right away,
        // so set it to "now" directly: it must not make the folder look recently used.
        setTimes(fixture.path("nested/b"), accessed: Int64(Date().timeIntervalSince1970), modified: year2018)

        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let nested = try #require(TreeEditor.find(fixture.path("nested"), under: root))
        let b = try #require(TreeEditor.find(fixture.path("nested/b"), under: root))
        #expect(b.newestUsed == year2018)          // b's own (fresh) access time is ignored
        #expect(b.lastUsed == year2018)
        #expect(nested.newestUsed == year2019)     // small.dat was read in 2019
        #expect(nested.newestModified == year2018)
    }

    @Test("Age buckets", arguments: [
        (Int64(3), 0), (Int64(20), 1), (Int64(100), 2), (Int64(300), 3), (Int64(800), 4), (Int64(2_000), 5),
    ])
    func buckets(daysOld: Int64, bucket: Int) {
        let now: Int64 = 1_800_000_000
        #expect(AgeBuckets.bucket(for: now - daysOld * AgeBuckets.day, now: now) == bucket)
        #expect(AgeBuckets.bucket(for: 0, now: now) == nil)
    }

    @Test("Big & untouched finds the top-most stale items")
    func untouched() throws {
        let fixture = try Fixture()
        // nested/b and everything in it: untouched since 2018. nested/a: used just now. big.bin: untouched.
        for path in ["nested/b/medium.dat", "nested/b/large.dat", "nested/b", "big.bin"] {
            setTimes(fixture.path(path), accessed: year2018, modified: year2018)
        }
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        var filter = UntouchedFilter(minimumBytes: 500_000, months: 6)
        filter.policy = DeletionPolicy(home: "/nonexistent-home", isReadOnlyVolume: { _ in false })
        let found = filter.matches(in: root, measure: .onDisk).map(\.friendlyPath)

        #expect(found.contains(fixture.path("nested/b")))           // the folder, as one row…
        #expect(!found.contains(fixture.path("nested/b/large.dat"))) // …not its files again
        #expect(!found.contains(fixture.path("nested")))            // nested/a is in use
        #expect(found.contains(fixture.path("big.bin")))
        #expect(!found.contains(fixture.path("clones")))            // created just now
        #expect(UntouchedFilter(minimumBytes: 5_000_000_000, months: 6).matches(in: root, measure: .onDisk).isEmpty)
    }

    @Test("Lens colors cover every tile, and highlighting dims the rest")
    func tileStyles() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let b = try #require(TreeEditor.find(fixture.path("nested/b"), under: root))
        let size = CGSize(width: 800, height: 500)

        for mode in [ColorMode.age, .lastUsed] {
            let tiles = TileSet(root: root, size: size, style: TileStyle(mode: mode))
            #expect(tiles.customColors?.count == tiles.tiles.count)
        }
        #expect(TileSet(root: root, size: size, style: TileStyle(mode: .type)).customColors == nil)
        #expect(TileSet(root: root, size: size, style: TileStyle(mode: .growth)).customColors == nil) // nothing to compare

        let highlighted = TileSet(root: root, size: size, style: TileStyle(highlight: [b.id]))
        let dimmed = try #require(highlighted.dimmed)
        for (tile, isDimmed) in zip(highlighted.tiles, dimmed) {
            if case .folder = tile.kind { continue }
            #expect(isDimmed != tile.node.isDescendant(of: b), "\(tile.node.name)")
        }
    }
}

@Suite("Big & untouched: apps and packages")
struct UntouchedPackageTests {
    /// Builds Old.app (2 MB, installed 2018, one file read today) and Photos.photoslibrary inside the fixture.
    private func makePackages(_ fixture: Fixture) throws {
        let fm = FileManager.default
        for package in ["Old.app/Contents/Resources", "Photos.photoslibrary/originals"] {
            try fm.createDirectory(at: fixture.root.appending(path: package), withIntermediateDirectories: true)
        }
        try Data(repeating: 1, count: 2_000_000).write(to: fixture.root.appending(path: "Old.app/Contents/Resources/big.dat"))
        try Data("plist".utf8).write(to: fixture.root.appending(path: "Old.app/Contents/Info.plist"))
        try Data(repeating: 2, count: 2_000_000).write(to: fixture.root.appending(path: "Photos.photoslibrary/originals/a.heic"))
        for path in ["Old.app/Contents/Resources/big.dat", "Old.app/Contents/Resources", "Old.app/Contents",
                     "Old.app", "Photos.photoslibrary/originals/a.heic", "Photos.photoslibrary/originals", "Photos.photoslibrary"] {
            setTimes(fixture.path(path), accessed: year2018, modified: year2018)
        }
        // A symlink created today (bundles are full of them, dated when the bundle was copied into place).
        try FileManager.default.createSymbolicLink(atPath: fixture.path("Old.app/Contents/Current"), withDestinationPath: "Resources")
        // The bundle folder itself touched today (like an App Store receipt refresh) isn't an update.
        setTimes(fixture.path("Old.app"), accessed: year2018, modified: Int64(Date().timeIntervalSince1970))
        // macOS reading the app's Info.plist today (as LaunchServices does) must not count as "used".
        setTimes(fixture.path("Old.app/Contents/Info.plist"), accessed: Int64(Date().timeIntervalSince1970), modified: year2018)
    }

    @Test("A never-opened app counts from install and is listed whole, not in pieces")
    func neverOpenedApp() throws {
        let fixture = try Fixture()
        try makePackages(fixture)
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        var filter = UntouchedFilter(minimumBytes: 1_000_000, months: 6)
        filter.policy = DeletionPolicy(home: "/nonexistent-home", isReadOnlyVolume: { _ in false })
        filter.lastOpened = { _ in nil }
        let found = filter.matches(in: root, measure: .onDisk).map(\.friendlyPath)
        #expect(found.contains(fixture.path("Old.app")))
        #expect(!found.contains { $0.hasPrefix(fixture.path("Old.app") + "/") })
        #expect(filter.describeUse(try #require(TreeEditor.find(fixture.path("Old.app"), under: root))).hasPrefix("never opened"))
    }

    @Test("An app opened recently isn't listed, and isn't broken into pieces either")
    func recentlyOpenedApp() throws {
        let fixture = try Fixture()
        try makePackages(fixture)
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        var filter = UntouchedFilter(minimumBytes: 1_000_000, months: 6)
        filter.policy = DeletionPolicy(home: "/nonexistent-home", isReadOnlyVolume: { _ in false })
        filter.lastOpened = { _ in Int64(Date().timeIntervalSince1970) - 3_600 }
        let found = filter.matches(in: root, measure: .onDisk).map(\.friendlyPath)
        #expect(!found.contains { $0.hasPrefix(fixture.path("Old.app")) })
    }

    @Test("Other packages are judged whole")
    func photosLibrary() throws {
        let fixture = try Fixture()
        try makePackages(fixture)
        setTimes(fixture.path("Photos.photoslibrary/originals/a.heic"), accessed: Int64(Date().timeIntervalSince1970), modified: year2018)
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        var filter = UntouchedFilter(minimumBytes: 1_000_000, months: 6)
        filter.policy = DeletionPolicy(home: "/nonexistent-home", isReadOnlyVolume: { _ in false })
        filter.lastOpened = { _ in nil }
        let found = filter.matches(in: root, measure: .onDisk).map(\.friendlyPath)
        // Used today (a photo was read), so not listed, and its insides aren't listed instead.
        #expect(!found.contains { $0.hasPrefix(fixture.path("Photos.photoslibrary")) })
    }
}

@Suite("Big & untouched: respects the Trash rules")
struct UntouchedPolicyTests {
    @Test("Never suggests what Move to Trash would refuse, but still looks inside protected folders")
    func respectsPolicy() throws {
        let fixture = try Fixture()
        for path in ["nested/b/medium.dat", "nested/b/large.dat", "nested/b", "big.bin"] {
            setTimes(fixture.path(path), accessed: year2018, modified: year2018)
        }
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        var filter = UntouchedFilter(minimumBytes: 500_000, months: 6)
        // Pretend the fixture is a home folder whose "nested" is a standard folder (like ~/Documents).
        filter.policy = DeletionPolicy(home: fixture.root.path, isReadOnlyVolume: { _ in false })
        let blockedBig = filter.policy.evaluate(try #require(TreeEditor.find(fixture.path("big.bin"), under: root)))
        #expect(!blockedBig.isBlocked)

        // Mark big.bin as a system file by evaluating with a policy that blocks it.
        var strict = filter
        strict.policy = DeletionPolicy(home: "/nonexistent-home", isReadOnlyVolume: { _ in true })
        #expect(strict.matches(in: root, measure: .onDisk).isEmpty) // read-only volume: nothing is removable

        let found = filter.matches(in: root, measure: .onDisk).map(\.friendlyPath)
        #expect(found.contains(fixture.path("nested/b")))
        #expect(found.contains(fixture.path("big.bin")))
    }
}
