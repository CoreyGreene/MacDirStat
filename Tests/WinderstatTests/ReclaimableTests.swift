import Foundation
import Testing
@testable import Winderstat

@Suite("Reclaimable size (APFS clones and hard links)")
struct ReclaimableTests {
    private func child(_ node: FileNode, _ path: String) throws -> FileNode {
        var current = node
        for part in path.split(separator: "/") {
            current = try #require(current.children.first { $0.name == part }, "missing \(part)")
        }
        return current
    }

    @Test("Pure clones free nothing on their own; the folder holding the whole family frees one copy")
    func cloneFamily() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let orig = try child(root, "clones/orig.bin")
        let copy = try child(root, "clones/copy.bin")
        let edited = try child(root, "clones/edited.bin")
        let clones = try child(root, "clones")

        #expect(orig.allocatedSize >= 800_000 && copy.allocatedSize >= 800_000) // du counts every copy in full
        #expect(orig.reclaimableSize == 0 && copy.reclaimableSize == 0)
        #expect(orig.sharesBlocks && copy.sharesBlocks)
        // Edited clone: only the overwritten blocks are its own.
        #expect(edited.reclaimableSize >= 8_192 && edited.reclaimableSize <= 32_768)
        // Folder: one copy of the family + the edited blocks (+ the folder entry itself, usually 0).
        let ownBlocks = clones.allocatedSize - orig.allocatedSize - copy.allocatedSize - edited.allocatedSize
        #expect(clones.reclaimableSize == ownBlocks + orig.allocatedSize + edited.reclaimableSize)
    }

    @Test("A family split across sibling folders is only reclaimable from their common parent")
    func splitFamily() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let left = try child(root, "split/left")
        let right = try child(root, "split/right")
        let split = try child(root, "split")
        let x = try child(root, "split/left/x.bin")

        #expect(left.reclaimableSize < 50_000 && right.reclaimableSize < 50_000)
        #expect(split.reclaimableSize >= x.allocatedSize)

        // Scanning just one side: the other member is outside, so nothing shared is reclaimable.
        let (leftOnly, _) = try DirectoryScanner().scan(path: fixture.path("split/left"))
        #expect(leftOnly.reclaimableSize < 50_000)
        #expect(leftOnly.allocatedSize >= 400_000)
    }

    @Test("Hard links: no single name is reclaimable, the folder with all names is")
    func hardLinks() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let a = try child(root, "hardlink-a")
        let b = try child(root, "hardlink-b")
        #expect(a.reclaimableSize == 0 && b.reclaimableSize == 0)
        #expect(a.sharesBlocks && b.sharesBlocks)
    }

    @Test("Whole fixture: reclaimable = on disk minus the extra clone copies")
    func rootTotal() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let big = try child(root, "big.bin")
        let orig = try child(root, "clones/orig.bin")
        let x = try child(root, "split/left/x.bin")
        let edited = try child(root, "clones/edited.bin")
        // du counts clone.bin, copy.bin and x-clone in full even though they share blocks; the edited
        // clone's shared part can't be traced to its family, so it's left out as well.
        let expected = root.allocatedSize - big.allocatedSize - orig.allocatedSize - x.allocatedSize
            - (edited.allocatedSize - edited.reclaimableSize)
        #expect(root.reclaimableSize == expected)
    }

    @Test("Plain files are fully reclaimable, and nothing is ever more reclaimable than its on-disk size")
    func invariants() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let plain = try child(root, "nested/b/large.dat")
        #expect(plain.reclaimableSize == plain.allocatedSize && !plain.sharesBlocks)
        var stack = [root]
        while let node = stack.popLast() {
            #expect(node.reclaimableSize >= 0 && node.reclaimableSize <= node.allocatedSize, "\(node.path)")
            stack.append(contentsOf: node.children)
        }
    }

    @Test("Treemap sized by reclaimable space drops pure clones")
    func treemapMeasure() throws {
        let fixture = try Fixture()
        let (root, _) = try DirectoryScanner().scan(path: fixture.root.path)
        let clones = try child(root, "clones")
        let copy = try child(root, "clones/copy.bin")
        let onDisk = TileSet(root: clones, size: CGSize(width: 400, height: 300), measure: .onDisk)
        let reclaimable = TileSet(root: clones, size: CGSize(width: 400, height: 300), measure: .reclaimable)
        #expect(onDisk.tiles.contains { $0.node === copy })
        #expect(!reclaimable.tiles.contains { $0.node === copy })
    }
}

@Suite("Compressed files")
struct CompressedFileTests {
    @Test("Rules for the cases where APFS reports private = 0 for unshared blocks")
    func rules() {
        let compressed = CloneAttributes.compressedFlag
        var info = CloneAttributes.Info()
        info.privateBytes = 0
        // Compressed (APFS reports its blocks as data fork, private 0): all reclaimable.
        #expect(CloneAttributes.reclaimableBytes(onDisk: 8_192, dataForkOnDisk: 8_192, bsdFlags: compressed, info: info) == 8_192)
        // Resource-fork-only file (classic Icon\r): all reclaimable.
        #expect(CloneAttributes.reclaimableBytes(onDisk: 151_552, dataForkOnDisk: 0, bsdFlags: 0, info: info) == 151_552)
        // Unedited clone: everything is in the shared data fork.
        #expect(CloneAttributes.reclaimableBytes(onDisk: 40_960, dataForkOnDisk: 40_960, bsdFlags: 0, info: info) == 0)
        // Compressed but flagged as sharing (cloned): trust private size.
        info.mayShareBlocks = true
        #expect(CloneAttributes.reclaimableBytes(onDisk: 8_192, dataForkOnDisk: 8_192, bsdFlags: compressed, info: info) == 0)
        // Edited clone with an 8 KB resource fork: 4 KB private data + the fork.
        info.privateBytes = 4_096
        #expect(CloneAttributes.reclaimableBytes(onDisk: 40_960, dataForkOnDisk: 32_768, bsdFlags: 0, info: info) == 12_288)
        // Not sharing, no private size looked up: all of it.
        #expect(CloneAttributes.reclaimableBytes(onDisk: 40_960, dataForkOnDisk: 40_960, bsdFlags: 0,
                                                 info: CloneAttributes.Info()) == 40_960)
    }

    @Test("A real compressed file from /Applications is fully reclaimable in both scanners")
    func realCompressedFile() throws {
        // Find a compressed file without scanning all of /Applications.
        let candidates = ["/Applications/Xcode.app/Contents/Resources", "/Applications/Safari.app/Contents/Resources",
                          "/System/Applications/Calculator.app/Contents/Resources"]
        var found: String?
        for folder in candidates {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            for name in names {
                var info = stat()
                let path = folder + "/" + name
                if lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                   info.st_flags & CloneAttributes.compressedFlag != 0, info.st_blocks > 0 {
                    found = path
                    break
                }
            }
            if found != nil { break }
        }
        let path = try #require(found, "no compressed file found to test with")
        for (root, _) in [try DirectoryScanner().scan(path: path), try POSIXScanner().scan(path: path)] {
            #expect(root.allocatedSize > 0)
            #expect(root.reclaimableSize == root.allocatedSize, "\(path)")
        }
    }
}
