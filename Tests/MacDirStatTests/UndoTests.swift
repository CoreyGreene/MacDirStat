import Foundation
import Testing
@testable import MacDirStat

@Suite("Undo Move to Trash")
@MainActor
struct UndoTests {
    private let lenient = DeletionPolicy(home: "/nonexistent-home", now: .distantPast, isReadOnlyVolume: { _ in false })

    private func child(_ node: FileNode, _ path: String) throws -> FileNode {
        var current = node
        for part in path.split(separator: "/") {
            current = try #require(current.children.first { $0.name == part }, "missing \(part)")
        }
        return current
    }

    private func makeTrash() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "macdirstat-faketrash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Putting an item back restores the file and every folder's totals")
    func restoreRoundTrip() async throws {
        let fixture = try Fixture()
        let trash = try makeTrash()
        defer { try? FileManager.default.removeItem(at: trash) }
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let b = try child(root, "nested/b")
        let large = try child(root, "nested/b/large.dat")
        let before = (root.allocatedSize, root.fileCount, b.allocatedSize, b.children.count)

        let moved = await Cleanup.perform(CleanupPlan.make(for: [large], scanRoot: root, policy: lenient),
                                          scanRoot: root, trasher: FakeTrash(folder: trash))
        let restored = await Cleanup.restore(moved.moved, scanRoot: root)

        #expect(restored.failures.isEmpty && restored.restored.count == 1)
        #expect(FileManager.default.fileExists(atPath: fixture.path("nested/b/large.dat")))
        #expect(large.parent === b && large.name == "large.dat")
        #expect((root.allocatedSize, root.fileCount, b.allocatedSize, b.children.count) == before)
        let (fresh, _) = try DirectoryScanner().scan(path: fixture.root.path)
        #expect(fresh.allocatedSize == root.allocatedSize)
    }

    @Test("Putting back moves the item out of a Trash that's inside the scan")
    func restoreFromTrashInsideScan() async throws {
        let fixture = try Fixture()
        let trashURL = fixture.root.appending(path: "Trash")
        try FileManager.default.createDirectory(at: trashURL, withIntermediateDirectories: false)
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let big = try child(root, "big.bin")

        let moved = await Cleanup.perform(CleanupPlan.make(for: [big], scanRoot: root, policy: lenient),
                                          scanRoot: root, trasher: FakeTrash(folder: trashURL))
        let trash = try child(root, "Trash")
        #expect(trash.children.contains { $0 === big })

        _ = await Cleanup.restore(moved.moved, scanRoot: root)
        #expect(big.parent === root && big.name == "big.bin")
        #expect(!trash.children.contains { $0 === big })
        #expect(trash.fileCount == 0)
    }

    @Test("Never overwrites: something new at the original spot keeps the item in the Trash")
    func restoreRefusesToOverwrite() async throws {
        let fixture = try Fixture()
        let trash = try makeTrash()
        defer { try? FileManager.default.removeItem(at: trash) }
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let small = try child(root, "nested/a/small.dat")
        let moved = await Cleanup.perform(CleanupPlan.make(for: [small], scanRoot: root, policy: lenient),
                                          scanRoot: root, trasher: FakeTrash(folder: trash))
        try Data("a new file with the same name".utf8).write(to: fixture.root.appending(path: "nested/a/small.dat"))

        let result = await Cleanup.restore(moved.moved, scanRoot: root)
        #expect(result.restored.isEmpty)
        #expect(result.failures.first?.message.contains("Something new") == true)
        #expect(FileManager.default.fileExists(atPath: moved.moved[0].trashedURL!.path))
        #expect(try String(contentsOfFile: fixture.path("nested/a/small.dat"), encoding: .utf8) == "a new file with the same name")
    }

    @Test("If the Trash was emptied, undo says so instead of failing silently")
    func restoreAfterTrashEmptied() async throws {
        let fixture = try Fixture()
        let trash = try makeTrash()
        defer { try? FileManager.default.removeItem(at: trash) }
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let small = try child(root, "nested/a/small.dat")
        let moved = await Cleanup.perform(CleanupPlan.make(for: [small], scanRoot: root, policy: lenient),
                                          scanRoot: root, trasher: FakeTrash(folder: trash))
        try FileManager.default.removeItem(at: moved.moved[0].trashedURL!) // "empty the Trash"

        let result = await Cleanup.restore(moved.moved, scanRoot: root)
        #expect(result.failures.first?.message.contains("no longer in the Trash") == true)
    }

    @Test("⌘Z puts it back, ⇧⌘Z moves it again, ⌘Z puts it back again")
    func undoRedoCycle() async throws {
        let fixture = try Fixture()
        let trash = try makeTrash()
        defer { try? FileManager.default.removeItem(at: trash) }
        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)
        let medium = try child(root, "nested/b/medium.dat")
        let path = fixture.path("nested/b/medium.dat")
        let total = root.allocatedSize

        let model = AppModel()
        let undo = UndoManager()
        undo.groupsByEvent = false // no event loop in tests: group by hand
        model.undoManager = undo
        model.trasher = FakeTrash(folder: trash)
        model.adopt(root: root, stats: stats)

        undo.beginUndoGrouping()
        let task = model.performCleanup(CleanupPlan.make(for: [medium], scanRoot: root, policy: lenient))
        undo.endUndoGrouping()
        await task?.value
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(undo.canUndo && undo.undoActionName == "Move to Trash")

        undo.undo()
        await model.pendingWork?.value
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(root.allocatedSize == total)
        #expect(undo.canRedo)
        #expect(model.selection === medium)

        undo.redo()
        await model.pendingWork?.value
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(undo.canUndo)

        undo.undo()
        await model.pendingWork?.value
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(root.allocatedSize == total)
    }

    @Test("A new scan clears undo steps that refer to the old tree")
    func newScanClearsUndo() throws {
        let fixture = try Fixture()
        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)
        let model = AppModel()
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: model) { _ in }
        undo.endUndoGrouping()
        #expect(undo.canUndo)
        model.adopt(root: root, stats: stats)
        #expect(!undo.canUndo)
    }
}

@Suite("Multi-select")
@MainActor
struct MultiSelectTests {
    @Test("Totals count items inside a selected folder once")
    func totals() throws {
        let fixture = try Fixture()
        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)
        let nested = try #require(root.children.first { $0.name == "nested" })
        let inner = try #require(nested.children.first { $0.name == "b" })
        let big = try #require(root.children.first { $0.name == "big.bin" })
        let model = AppModel()
        model.adopt(root: root, stats: stats)

        model.selectedNodes = [nested, inner, big]
        let summary = try #require(model.selectionSummary)
        #expect(summary.count == 2)
        #expect(summary.onDisk == nested.allocatedSize + big.allocatedSize)

        model.selectedNodes = [big]
        #expect(model.selectionSummary == nil) // one item: the status bar shows nothing extra
    }

    @Test("⌘-click in the treemap adds and removes; a plain click replaces")
    func treemapClicks() throws {
        let fixture = try Fixture()
        let (root, stats) = try DirectoryScanner().scan(path: fixture.root.path)
        let a = root.children[0], b = root.children[1], c = root.children[2]
        let model = AppModel()
        model.adopt(root: root, stats: stats)

        model.selectFromTreemap(a)
        model.selectFromTreemap(b, extending: true)
        #expect(model.selectedNodes.map(\.id) == [a.id, b.id] && model.selection === b)
        model.selectFromTreemap(a, extending: true)
        #expect(model.selectedNodes.map(\.id) == [b.id])
        model.selectFromTreemap(c)
        #expect(model.selectedNodes.map(\.id) == [c.id])
    }
}
