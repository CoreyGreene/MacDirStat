import Foundation
import Testing
@testable import MacDirStat

/// A throwaway history database.
private func temporaryStore(_ thresholds: HistoryStore.Thresholds = .init(minimumFolderBytes: 50_000,
                                                                          minimumFileBytes: 500_000,
                                                                          alwaysKeepDepth: 1)) throws -> (HistoryStore, URL) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "macdirstat-history-\(UUID().uuidString)")
    let url = folder.appending(path: "history.sqlite")
    return (try HistoryStore(url: url, thresholds: thresholds), folder)
}

@Suite("History store")
struct HistoryStoreTests {
    @Test("Saves the folders and files worth keeping, with their sizes")
    func saveAndLoad() throws {
        let fixture = try Fixture()
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)

        let snapshot = try store.save(root: root, stats: stats)
        let entries = try store.entries(of: snapshot.id)

        #expect(snapshot.onDisk == root.allocatedSize && snapshot.files == stats.files)
        #expect(snapshot.entryCount == entries.count)
        // Root and big folders are kept, with exact sizes.
        let rootEntry = try #require(entries[root.friendlyPath])
        #expect(rootEntry.onDisk == root.allocatedSize && rootEntry.files == root.fileCount && rootEntry.isDirectory)
        let nested = try #require(root.children.first { $0.name == "nested" })
        #expect(entries[nested.friendlyPath]?.onDisk == nested.allocatedSize)
        // Big file (1 MB ≥ 500 KB) kept; small file (30 KB) not.
        #expect(entries[fixture.path("big.bin")]?.isDirectory == false)
        #expect(entries[fixture.path("nested/a/small.dat")] == nil)
        // Small folder below depth 1 (nested/a ≈ 32 KB) skipped; at depth 1, small folders are kept anyway.
        #expect(entries[fixture.path("nested/a")] == nil)
        #expect(entries[fixture.path("empty")] != nil)
        // Every kept item really is big enough or shallow enough.
        for (path, entry) in entries where path != root.friendlyPath {
            let depth = path.dropFirst(root.friendlyPath.count).split(separator: "/").count
            if entry.isDirectory {
                #expect(depth <= 1 || entry.onDisk >= 50_000, "\(path)")
            } else {
                #expect(entry.onDisk >= 500_000 || entry.logical >= 500_000, "\(path)")
            }
        }
    }

    @Test("Paths are stored once; repeat scans only add numbers")
    func pathsShared() throws {
        let fixture = try Fixture()
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)

        let first = try store.save(root: root, stats: stats, date: Date(timeIntervalSince1970: 1_000))
        let paths = try store.pathCount()
        let second = try store.save(root: root, stats: stats, date: Date(timeIntervalSince1970: 2_000))
        #expect(try store.pathCount() == paths)
        #expect(try store.snapshots().map(\.id) == [second.id, first.id]) // newest first
    }

    @Test("History is per folder")
    func perFolder() throws {
        let fixture = try Fixture()
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)
        let (nested, nestedStats) = try DirectoryScanner().scan(path: fixture.path("nested"))
        try store.save(root: root, stats: stats)
        try store.save(root: nested, stats: nestedStats)
        try store.save(root: root, stats: stats)

        #expect(try store.snapshots(of: root.friendlyPath).count == 2)
        #expect(try store.snapshots(of: nested.friendlyPath).count == 1)
        #expect(try store.snapshots(of: "/nowhere").isEmpty)
    }

    @Test("Deleting a snapshot removes its entries and any paths nothing else uses")
    func delete() throws {
        let fixture = try Fixture()
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)
        let first = try store.save(root: root, stats: stats)
        let paths = try store.pathCount()
        let second = try store.save(root: root, stats: stats)

        try store.delete(snapshotID: second.id)
        #expect(try store.snapshots().map(\.id) == [first.id])
        #expect(try store.pathCount() == paths) // still used by the first snapshot
        #expect(try store.entries(of: second.id).isEmpty)

        try store.delete(snapshotID: first.id)
        #expect(try store.pathCount() == 0)
    }

    @Test("Reopening an existing database keeps its snapshots")
    func reopen() throws {
        let fixture = try Fixture()
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)
        try store.save(root: root, stats: stats)

        let reopened = try HistoryStore(url: folder.appending(path: "history.sqlite"))
        #expect(try reopened.snapshots().count == 1)
    }

    @Test("Whole-disk scans are stored under the familiar path")
    func dataVolumeRoot() {
        let root = FileNode(name: "/System/Volumes/Data", kind: .directory)
        let users = FileNode(name: "Users", kind: .directory)
        users.parent = root
        root.children = [users]
        #expect(users.friendlyPath == "/Users")
        #expect(root.displayName == "Macintosh HD")
    }
}

@Suite("History in the app")
@MainActor
struct HistoryModelTests {
    @Test("Each scan is saved and the list shows the change since the last one")
    func modelSavesAndLists() async throws {
        let fixture = try Fixture()
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel()
        model.historyStoreOverride = store
        model.saveScans = true

        let (first, firstStats) = try DirectoryScanner().scan(path: fixture.root.path)
        model.adopt(root: first, stats: firstStats)
        await model.saveSnapshot(root: first, stats: firstStats)?.value
        #expect(model.history.count == 1)

        try Data(count: 2_000_000).write(to: fixture.root.appending(path: "grew.bin"))
        let (second, secondStats) = try DirectoryScanner().scan(path: fixture.root.path)
        model.adopt(root: second, stats: secondStats)
        await model.saveSnapshot(root: second, stats: secondStats)?.value
        #expect(model.history.count == 2)
        #expect(model.history[0].onDisk - model.history[1].onDisk >= 2_000_000)

        model.deleteSnapshot(model.history[1])
        #expect(model.history.count == 1)
        #expect(try store.snapshots().count == 1)
    }

    @Test("With saving off, nothing is written")
    func savingOff() async throws {
        let fixture = try Fixture()
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel()
        model.historyStoreOverride = store
        let previous = model.saveScans
        model.saveScans = false
        defer { model.saveScans = previous }

        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)
        model.adopt(root: root, stats: stats)
        await model.saveSnapshot(root: root, stats: stats)?.value
        #expect(try store.snapshots().isEmpty)
    }
}
