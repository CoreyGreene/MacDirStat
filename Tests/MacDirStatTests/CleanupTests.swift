import Foundation
import Testing
@testable import MacDirStat

/// A pretend Trash: moves items into a folder inside the test fixture, and can be told to fail.
struct FakeTrash: Trasher {
    let folder: URL
    var failing: Set<String> = []

    func trash(_ url: URL) throws -> URL? {
        if failing.contains(url.lastPathComponent) {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
        }
        let destination = folder.appending(path: url.lastPathComponent + " (trashed)")
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}

/// Keeps synthetic trees alive: `FileNode.parent` is weak, so a tree needs its root held somewhere.
final class TreeKeeper: @unchecked Sendable {
    static let shared = TreeKeeper()
    private let lock = NSLock()
    private var roots: [FileNode] = []
    func keep(_ root: FileNode) { lock.lock(); roots.append(root); lock.unlock() }
}

@Suite("Deletion policy")
struct DeletionPolicyTests {
    /// Builds a node at `path` (with plain ancestors) without touching the disk.
    private func node(_ path: String, modified: Int64 = 1_000_000_000, children: [String] = []) -> FileNode {
        let root = FileNode(name: "/", kind: .directory)
        TreeKeeper.shared.keep(root)
        var current = root
        let parts = path.split(separator: "/").map(String.init)
        for (i, part) in parts.enumerated() {
            let last = i == parts.count - 1
            let next = FileNode(name: part, kind: last && children.isEmpty && part.contains(".") && !part.hasSuffix(".app") ? .file : .directory)
            next.parent = current
            current.children.append(next)
            current = next
        }
        for name in children {
            let child = FileNode(name: name, kind: .directory)
            child.parent = current
            current.children.append(child)
        }
        current.modified = modified
        return current
    }

    private let policy = DeletionPolicy(home: "/Users/me", now: Date(timeIntervalSince1970: 1_800_000_000),
                                        isReadOnlyVolume: { _ in false })

    @Test("System areas, standard folders and the Trash itself are blocked", arguments: [
        "/System/Library/Frameworks/AppKit.framework", "/usr/bin/zip", "/bin/ls", "/private/var/folders/xy",
        "/Users/me", "/Users/me/Library", "/Users/me/Documents", "/Users/me/.Trash", "/Users/me/.Trash/old.zip",
        "/Applications", "/Library", "/Users", "/System/Volumes/Data",
    ])
    func blocked(path: String) {
        #expect(policy.evaluate(node(path)).isBlocked, "\(path) should be blocked")
    }

    @Test("Ordinary things are allowed", arguments: [
        "/Users/me/Downloads/movie.mov", "/Users/me/Documents/repos/old-project", "/usr/local/Cellar/thing",
        "/Applications/Some.app", "/opt/homebrew/Cellar/llvm",
    ])
    func allowed(path: String) {
        #expect(!policy.evaluate(node(path)).isBlocked, "\(path) should be allowed")
    }

    @Test("Data-volume paths are judged by where users see them")
    func dataVolumePaths() {
        #expect(policy.evaluate(node("/System/Volumes/Data/Users/me")).isBlocked)
        #expect(!policy.evaluate(node("/System/Volumes/Data/Users/me/Downloads/a.zip")).isBlocked)
        #expect(policy.evaluate(node("/System/Volumes/Data/private/var/db/x")).isBlocked)
    }

    @Test("Read-only volumes and the scanned folder itself are blocked")
    func readOnlyAndScanRoot() {
        let readOnly = DeletionPolicy(home: "/Users/me", isReadOnlyVolume: { _ in true })
        #expect(readOnly.evaluate(node("/Volumes/Backup/file.txt")).isBlocked)
        let scanned = node("/Users/me/Downloads/big")
        #expect(policy.evaluate(scanned, scanRoot: scanned).isBlocked)
    }

    @Test("Warnings: Library, iCloud Drive, apps, git repos, recent changes")
    func warnings() {
        func warnings(_ n: FileNode) -> String { policy.evaluate(n).warnings.joined(separator: " | ") }
        #expect(warnings(node("/Users/me/Library/Caches/com.example")).contains("~/Library"))
        #expect(warnings(node("/Users/me/Library/Mobile Documents/com~apple~CloudDocs/a.pdf")).contains("iCloud"))
        #expect(warnings(node("/Applications/Some.app")).contains("app"))
        #expect(warnings(node("/Users/me/Documents/repos/proj", children: [".git", "src"])).contains("git"))
        #expect(warnings(node("/Users/me/Downloads/new.zip", modified: 1_800_000_000 - 3_600)).contains("24 hours"))
        #expect(policy.evaluate(node("/Users/me/Downloads/old.zip")).warnings.isEmpty)
    }

    @Test("A plan drops items already covered by a selected folder")
    func planDedupes() {
        let folder = node("/Users/me/Downloads/stuff", children: ["inner"])
        let inner = folder.children[0]
        let plan = CleanupPlan.make(for: [inner, folder, folder], scanRoot: nil, policy: policy)
        #expect(plan.items.count == 1 && plan.items[0].node === folder)
    }
}

@Suite("Move to Trash")
@MainActor
struct CleanupTests {
    private func child(_ node: FileNode, _ path: String) throws -> FileNode {
        var current = node
        for part in path.split(separator: "/") {
            current = try #require(current.children.first { $0.name == part }, "missing \(part)")
        }
        return current
    }

    /// Policy that ignores the fixture's own (recent) dates and temp location.
    private let lenient = DeletionPolicy(home: "/nonexistent-home", now: .distantPast, isReadOnlyVolume: { _ in false })

    @Test("Trashing a file updates every ancestor's totals exactly")
    func updatesAncestors() async throws {
        let fixture = try Fixture()
        let trash = FileManager.default.temporaryDirectory.appending(path: "macdirstat-faketrash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: trash) }

        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let large = try child(root, "nested/b/large.dat")
        let b = try child(root, "nested/b")
        let nested = try child(root, "nested")
        let before = [root, nested, b].map { ($0.allocatedSize, $0.logicalSize, $0.reclaimableSize, $0.fileCount) }
        let size = (large.allocatedSize, large.logicalSize, large.reclaimableSize)

        let plan = CleanupPlan.make(for: [large], scanRoot: root, policy: lenient)
        let result = await Cleanup.perform(plan, scanRoot: root, trasher: FakeTrash(folder: trash))

        #expect(result.failures.isEmpty && result.moved.count == 1)
        #expect(result.bytesMoved == size.0)
        for (node, old) in zip([root, nested, b], before) {
            #expect(node.allocatedSize == old.0 - size.0, "\(node.name) on disk")
            #expect(node.logicalSize == old.1 - size.1, "\(node.name) logical")
            #expect(node.reclaimableSize == old.2 - size.2, "\(node.name) reclaimable")
            #expect(node.fileCount == old.3 - 1, "\(node.name) files")
        }
        #expect(!b.children.contains { $0 === large })
        #expect(large.parent == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.path("nested/b/large.dat")))

        // The tree after the edit matches a fresh scan.
        let (rescanned, _) = try DirectoryScanner().scan(path: fixture.root.path)
        #expect(rescanned.allocatedSize == root.allocatedSize)
        #expect(try child(rescanned, "nested").allocatedSize == nested.allocatedSize)
        let order = nested.children.map(\.allocatedSize)
        #expect(order == order.sorted(by: >))
    }

    @Test("When the Trash is inside the scan, the item shows up there and the total stays the same")
    func trashInsideScan() async throws {
        let fixture = try Fixture()
        let trashURL = fixture.root.appending(path: "Trash")
        try FileManager.default.createDirectory(at: trashURL, withIntermediateDirectories: false)
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let total = root.allocatedSize
        let big = try child(root, "big.bin")

        let plan = CleanupPlan.make(for: [big], scanRoot: root, policy: lenient)
        _ = await Cleanup.perform(plan, scanRoot: root, trasher: FakeTrash(folder: trashURL))

        let trash = try child(root, "Trash")
        #expect(trash.children.contains { $0 === big })
        #expect(big.name == "big.bin (trashed)")
        #expect(big.path == fixture.path("Trash/big.bin (trashed)"))
        #expect(trash.allocatedSize >= big.allocatedSize)
        #expect(root.allocatedSize == total)
    }

    @Test("A failed item stays put and is reported; the rest still move")
    func partialFailure() async throws {
        let fixture = try Fixture()
        let trash = FileManager.default.temporaryDirectory.appending(path: "macdirstat-faketrash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: trash) }
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let total = root.allocatedSize
        let small = try child(root, "nested/a/small.dat")
        let medium = try child(root, "nested/b/medium.dat")

        let plan = CleanupPlan.make(for: [small, medium], scanRoot: root, policy: lenient)
        let result = await Cleanup.perform(plan, scanRoot: root,
                                           trasher: FakeTrash(folder: trash, failing: ["medium.dat"]))
        #expect(result.moved.count == 1 && result.failures.count == 1)
        #expect(result.failures[0].message.contains("permission"))
        #expect(medium.parent != nil && FileManager.default.fileExists(atPath: fixture.path("nested/b/medium.dat")))
        #expect(root.allocatedSize == total - small.allocatedSize)
    }

    @Test("Removing clones flags reclaimable sizes as needing a rescan")
    func staleAfterClones() async throws {
        let fixture = try Fixture()
        let trash = FileManager.default.temporaryDirectory.appending(path: "macdirstat-faketrash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: trash) }
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)

        let plain = CleanupPlan.make(for: [try child(root, "nested/a")], scanRoot: root, policy: lenient)
        #expect(!(await Cleanup.perform(plain, scanRoot: root, trasher: FakeTrash(folder: trash))).sizesMayBeStale)
        let clones = CleanupPlan.make(for: [try child(root, "split/right")], scanRoot: root, policy: lenient)
        #expect(await Cleanup.perform(clones, scanRoot: root, trasher: FakeTrash(folder: trash)).sizesMayBeStale)
    }

    @Test("Blocked items never reach the Trash")
    func blockedNeverMoves() async throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let plan = CleanupPlan.make(for: [root], scanRoot: root, policy: lenient) // the scanned folder itself
        #expect(plan.items.isEmpty && plan.blocked.count == 1)
        let result = await Cleanup.perform(plan, scanRoot: root, trasher: FakeTrash(folder: fixture.root))
        #expect(result.moved.isEmpty)
    }

    @Test("Finds nodes by familiar or Data-volume path")
    func findByPath() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        #expect(TreeEditor.find(fixture.path("nested/b"), under: root)?.name == "b")
        #expect(TreeEditor.find(fixture.root.path, under: root) === root)
        #expect(TreeEditor.find("/somewhere/else", under: root) == nil)
    }
}

/// Uses the real Trash once: moves a tiny, clearly named file in and straight back out.
@Suite("System Trash")
struct SystemTrashTests {
    @Test("Round trip through the real Trash")
    func roundTrip() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "macdirstat-roundtrip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "macdirstat-trash-roundtrip-test.txt")
        try Data("MacDirStat test file. Safe to delete.".utf8).write(to: file)

        let trashed = try #require(try SystemTrash().trash(file))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: trashed.path))
        #expect(trashed.path.contains("/.Trash"))
        try FileManager.default.moveItem(at: trashed, to: file) // put it back
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}
