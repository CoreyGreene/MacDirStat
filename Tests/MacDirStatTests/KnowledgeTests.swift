import Foundation
import Testing
@testable import MacDirStat

@Suite("Knowledge base")
struct KnowledgeTests {
    let guide = KnowledgeBase(entries: KnowledgeBase.builtIn, home: "/Users/me")

    @Test("Path patterns: *, ** and globs", arguments: [
        ("/a/*/c", "/a/b/c", true), ("/a/*/c", "/a/b/x/c", false),
        ("/a/**/c", "/a/c", true), ("/a/**/c", "/a/b/x/c", true), ("/a/**/c", "/a/b/x", false),
        ("**/node_modules", "/Users/me/p/node_modules", true), ("**/node_modules", "/node_modules", true),
        ("/p/*.photoslibrary", "/p/Photos Library.photoslibrary", true), ("/p/*.photoslibrary", "/p/x.photos", false),
    ])
    func patterns(pattern: String, path: String, matches: Bool) {
        let split = { (s: String) in s.split(separator: "/").map(String.init)[...] }
        #expect(KnowledgeBase.matches(pattern: split(pattern), path: split(path)) == matches)
    }

    @Test("The most specific entry wins", arguments: [
        ("/Users/me/Library/Caches/Homebrew", "Homebrew download cache"),
        ("/Users/me/Library/Caches/com.example.app", "An app's cache"),
        ("/Users/me/Library/Caches", "App caches"),
        ("/Users/me/Library/Developer/Xcode/iOS DeviceSupport", "iPhone/iPad debug symbols"),
        ("/Users/me/Library/Developer/Xcode/watchOS DeviceSupport", "Device debug symbols"),
        ("/Users/me/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", "Docker disk image"),
        ("/Users/me/Library/Containers/com.docker.docker", "Docker Desktop"),
        ("/Users/me/.cache/huggingface/hub/models--mlx-community--Qwen3", "A downloaded Hugging Face model"),
        ("/Users/me/Documents/repos/site/node_modules", "Node.js dependencies"),
        ("/Users/me/Pictures/Photos Library.photoslibrary", "Photos library"),
        ("/Applications/iMovie.app", "An app"),
        ("/Users/me/Library/Developer/Xcode/DerivedData/ModuleCache.noindex", "Xcode module cache"),
    ])
    func specificity(path: String, name: String) {
        #expect(guide.entry(forPath: path)?.name == name)
    }

    @Test("Exact names beat globs, even when the glob is listed first")
    func exactBeatsGlob() {
        let entries = [KnowledgeEntry("/x/*.app", "Any app", .costly, "Glob entry."),
                       KnowledgeEntry("/x/Foo.app", "Foo", .safe, "Exact entry.")]
        #expect(KnowledgeBase(entries: entries).entry(forPath: "/x/Foo.app")?.name == "Foo")
        #expect(KnowledgeBase(entries: entries).entry(forPath: "/x/Bar.app")?.name == "Any app")
    }

    @Test("Unknown paths have no entry")
    func unknown() {
        #expect(guide.entry(forPath: "/Users/me/Documents/taxes") == nil)
        #expect(guide.entry(forPath: "/Users/other/Library/Caches") == nil) // ~ is this user's home only
    }

    @Test("Items inside a known folder say so")
    func inside() {
        let root = FileNode(name: "/Users/me/Library/Developer/Xcode/DerivedData", kind: .directory)
        TreeKeeper.shared.keep(root)
        let project = FileNode(name: "MyApp-abc", kind: .directory)
        let file = FileNode(name: "index.db", kind: .file)
        project.parent = root; root.children = [project]
        file.parent = project; project.children = [file]

        let match = try! #require(guide.lookup(file))
        #expect(match.isInside && match.node === project && match.entry.name == "One project's Xcode build data")
        #expect(guide.lookup(project)?.isInside == false)
    }

    @Test("Every built-in entry is complete and unique")
    func entriesAreSound() {
        #expect(Set(KnowledgeBase.builtIn.map(\.pattern)).count == KnowledgeBase.builtIn.count)
        for entry in KnowledgeBase.builtIn {
            #expect(!entry.name.isEmpty && entry.explanation.count > 20, "\(entry.pattern)")
            #expect(entry.pattern.hasPrefix("~/") || entry.pattern.hasPrefix("/") || entry.pattern.hasPrefix("**/"), "\(entry.pattern)")
            #expect(entry.explanation.hasSuffix("."), "\(entry.pattern)")
        }
        #expect(KnowledgeBase.builtIn.count >= 40)
    }

    @Test("The real home folder expands ~")
    func realHome() {
        #expect(KnowledgeBase.shared.entry(forPath: NSHomeDirectory() + "/Library/Developer/Xcode/iOS DeviceSupport")?.safety == .safe)
    }
}

@Suite("Knowledge in the Trash sheet")
struct KnowledgePolicyTests {
    private func node(_ path: String) -> FileNode {
        let root = FileNode(name: "/", kind: .directory)
        TreeKeeper.shared.keep(root)
        var current = root
        for part in path.split(separator: "/") {
            let next = FileNode(name: String(part), kind: .directory)
            next.parent = current
            current.children = [next]
            current = next
        }
        return current
    }

    let policy = DeletionPolicy(home: "/Users/me", now: Date(timeIntervalSince1970: 1_800_000_000), isReadOnlyVolume: { _ in false },
                                knowledge: KnowledgeBase(entries: KnowledgeBase.builtIn, home: "/Users/me"))

    @Test("\"Don't delete here\" and \"slow to get back\" items get a warning to acknowledge")
    func warnings() {
        let photos = policy.evaluate(node("/Users/me/Pictures/Photos Library.photoslibrary"))
        #expect(!photos.isBlocked)
        #expect(photos.warnings.contains { $0.contains("Photos library: don't delete here") })

        let backup = policy.evaluate(node("/Users/me/Library/Application Support/MobileSync/Backup/ABC123"))
        #expect(backup.warnings.contains { $0.contains("Inside iPhone & iPad backups") })
    }

    @Test("Safe items get no extra warning")
    func safeItems() {
        let derived = policy.evaluate(node("/Users/me/Documents/repos/site/node_modules"))
        #expect(derived.warnings.isEmpty)
    }
}
