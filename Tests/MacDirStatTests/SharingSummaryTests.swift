import Foundation
import Testing
@testable import MacDirStat

@Suite("Shared space in the inspector")
struct SharingSummaryTests {
    private func find(_ relative: String, in root: FileNode, _ fixture: Fixture) throws -> FileNode {
        try #require(TreeEditor.find(fixture.path(relative), under: root))
    }

    @Test("A clone pair lists the other copy and what deleting one or both frees")
    func clonePair() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        TreeKeeper.shared.keep(root)
        let big = try find("big.bin", in: root, fixture)
        let clone = try find("clone.bin", in: root, fixture)

        let summary = try #require(SharingSummary.of(big, root: root))
        #expect(summary.kind == .clone)
        #expect(summary.others.map(\.name) == ["clone.bin"])
        #expect(summary.outside == 0 && summary.copies == 2)
        #expect(summary.freedAlone == 0)
        // Both copies gone: the 1 MB they share comes back, once.
        let together = try #require(summary.freedTogether)
        #expect(together >= 1_000_000 && together < 2 * 1_000_000)
        #expect(SharingSummary.of(clone, root: root)?.others.map(\.name) == ["big.bin"])
    }

    @Test("A copy outside the scanned folder is counted but not listed, and nothing is promised")
    func copyOutsideScan() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.path("split/left"))
        TreeKeeper.shared.keep(root)
        let file = try #require(root.children.first { $0.name == "x.bin" })

        let summary = try #require(SharingSummary.of(file, root: root))
        #expect(summary.kind == .clone && summary.others.isEmpty && summary.outside == 1)
        #expect(summary.freedTogether == nil)
    }

    @Test("Hard links: one name holds the size, deleting one name frees nothing")
    func hardLinks() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        TreeKeeper.shared.keep(root)
        let a = try find("hardlink-a", in: root, fixture)
        let b = try find("hardlink-b", in: root, fixture)

        let summaryB = try #require(SharingSummary.of(b, root: root))
        #expect(summaryB.kind == .hardLink && summaryB.copies == 2 && summaryB.freedAlone == 0)
        #expect(summaryB.countedUnder === a) // alphabetically first name
        #expect(SharingSummary.of(a, root: root)?.countedUnder == nil)
        #expect((summaryB.freedTogether ?? 0) >= 200_000)
    }

    @Test("An edited clone is partly shared with a file macOS doesn't name")
    func editedClone() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        TreeKeeper.shared.keep(root)
        let edited = try find("clones/edited.bin", in: root, fixture)

        let summary = try #require(SharingSummary.of(edited, root: root, isReadOnly: { _ in false }))
        #expect(summary.kind == .untraced && summary.others.isEmpty)
        #expect(summary.sharedBytes > 0 && summary.freedAlone < edited.allocatedSize)
    }

    @Test("Plain files say nothing; folders explain the gap between On Disk and Reclaimable")
    func plainAndFolders() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        TreeKeeper.shared.keep(root)
        #expect(SharingSummary.of(try find("nested/a", in: root, fixture), root: root) == nil)
        #expect(SharingSummary.of(try find("dated.txt", in: root, fixture), root: root) == nil)

        let folder = try #require(SharingSummary.of(root, root: root))
        #expect(folder.kind == .folder)
        #expect(folder.sharedBytes == root.allocatedSize - root.reclaimableSize)
    }

    @Test("A copy moved out of the scanned tree is no longer listed")
    func detachedCopy() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        TreeKeeper.shared.keep(root)
        let big = try find("big.bin", in: root, fixture)
        let clone = try find("clone.bin", in: root, fixture)
        let elsewhere = FileNode(name: "/elsewhere", kind: .directory)
        TreeKeeper.shared.keep(elsewhere)
        root.children.removeAll { $0 === clone }
        clone.parent = elsewhere
        elsewhere.children = [clone]

        let summary = try #require(SharingSummary.of(big, root: root))
        #expect(summary.others.isEmpty && summary.outside == 1 && summary.freedTogether == nil)
    }
}
