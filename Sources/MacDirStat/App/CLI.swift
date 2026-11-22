import AppKit
import SwiftUI

/// Command-line helpers for checking scan results against `du` and rendering the treemap to a PNG.
enum CLI {
    static func runScan(_ path: String, engine: String) throws -> (FileNode, ScanStats) {
        engine == "posix" ? try POSIXScanner().scan(path: path) : try DirectoryScanner().scan(path: path)
    }

    static func scan(_ rawPath: String, engine: String = "fast", saveTo database: URL? = nil) {
        let path = (rawPath as NSString).expandingTildeInPath
        do {
            let (root, stats) = try runScan(path, engine: engine)
            if let database {
                let start = Date()
                let snapshot = try HistoryStore(url: database).save(root: root, stats: stats)
                print("Saved snapshot #\(snapshot.id): \(snapshot.entryCount.formatted()) items in "
                      + "\(String(format: "%.2f", Date().timeIntervalSince(start)))s → \(database.path)")
            }
            print("Engine:   \(engine == "posix" ? "posix (reference)" : "fast (getattrlistbulk, parallel)")")
            print("Scanned:  \(root.friendlyPath == root.path ? root.path : "\(root.displayName) (\(root.path))")")
            print("On disk:  \(root.allocatedSize / 1024) KiB (\(formatBytes(root.allocatedSize)))   ← compare with `du -sk`")
            print("Reclaim:  \(root.reclaimableSize / 1024) KiB (\(formatBytes(root.reclaimableSize)))   ← space deleting it would free (clones counted once)")
            print("Logical:  \(formatBytes(root.logicalSize))")
            print("Files:    \(stats.files)   Folders: \(stats.directories)   Time: \(String(format: "%.2f", stats.duration))s")
            print("Unreadable folders: \(stats.unreadablePaths.count)   Hard-link duplicates: \(stats.hardLinkDuplicates)   "
                + "iCloud-only: \(stats.cloudPlaceholders)   Other volumes skipped: \(stats.otherVolumesSkipped)")
            print("\nLargest items:")
            for child in root.children.prefix(15) {
                let kib = String(child.allocatedSize / 1024)
                let pad = String(repeating: " ", count: max(0, 12 - kib.count))
                let unique = child.reclaimableSize < child.allocatedSize ? "   (reclaimable \(child.reclaimableSize / 1024) KiB)" : ""
                print("\(pad)\(kib) KiB  \(child.name)\(child.isDirectory ? "/" : "")\(unique)")
            }
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    /// Prints the disk bar's slices, optionally with a folder scan placed in it.
    static func disk(scanning rawPath: String?, renderOutput: String? = nil) {
        guard let summary = DiskLayout.load() else {
            FileHandle.standardError.write(Data("error: couldn't read the APFS layout\n".utf8))
            exit(1)
        }
        var scanned: Int64?
        var name = "", whole = false, unreadable = 0
        if let rawPath {
            let path = (rawPath as NSString).expandingTildeInPath
            if let (root, stats) = try? DirectoryScanner().scan(path: path) {
                scanned = root.reclaimableSize
                name = root.displayName
                whole = Firmlinks.isDataVolumeRoot(path)
                unreadable = stats.unreadablePaths.count
            }
        }
        let container = summary.container
        print("Container \(container.reference): capacity \(formatBytes(container.capacity)), used \(formatBytes(container.used)), "
              + "free \(formatBytes(container.free)), purgeable \(summary.purgeable.map(formatBytes) ?? "?")")
        print("Volumes: " + container.volumes.map { "\($0.roles.first ?? $0.name) \(formatBytes($0.bytesInUse))" }.joined(separator: ", "))
        print("Snapshots: \(summary.snapshotNames.isEmpty ? "none" : summary.snapshotNames.joined(separator: ", "))")
        let segments = DiskBarModel.segments(for: summary, scannedBytes: scanned, scanName: name,
                                             wholeVolume: whole, unreadableFolders: unreadable)
        for segment in segments {
            let percent = Double(segment.bytes) / Double(container.capacity) * 100
            print(String(format: "  %-22@ %10@  %5.1f%%   ", segment.label as NSString, formatBytes(segment.bytes) as NSString, percent)
                  + segment.detail)
        }
        let total = segments.reduce(0) { $0 + $1.bytes }
        print("  slices add up to \(formatBytes(total)) of \(formatBytes(container.capacity))\(total == container.capacity ? " ✓" : " ✗")")
        print("Full Disk Access: \(FullDiskAccess.isGranted() ? "granted" : "not granted") (for the process running this)")
        if let output = renderOutput {
            MainActor.assumeIsolated {
                let view = DiskBar(summary: summary, segments: segments)
                    .frame(width: 1100)
                    .background(Color(white: 0.97))
                    .environment(\.colorScheme, .light)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.cgImage,
                   let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: (output as NSString).expandingTildeInPath))
                    print("Rendered disk bar → \(output)")
                }
            }
        }
    }

    /// Scans `folder`, compares it with its newest saved snapshot, prints what changed, and optionally
    /// renders the Growth treemap.
    @MainActor
    static func compare(_ rawPath: String, database: URL, png: String?, save: Bool) {
        let path = (rawPath as NSString).expandingTildeInPath
        do {
            let store = try HistoryStore(url: database)
            let (root, stats) = try DirectoryScanner().scan(path: path)
            guard let baseline = try store.snapshots(of: root.friendlyPath).first else {
                print("No saved snapshot of \(root.friendlyPath) yet. Run --scan \(rawPath) --save first.")
                exit(1)
            }
            let comparison = Comparison.make(baseline: baseline, newer: nil, before: try store.entries(of: baseline.id),
                                             after: HistoryStore.entries(from: store.capture(root: root, stats: stats)),
                                             root: root, measure: .onDisk)
            let diff = comparison.diff
            print("\(root.friendlyPath) since \(baseline.date.formatted(date: .abbreviated, time: .standard)): "
                  + "\(formatBytes(diff.total?.before ?? 0)) → \(formatBytes(diff.total?.after ?? 0))")
            for change in diff.highlights.prefix(15) {
                let delta = (change.delta >= 0 ? "+" : "−") + formatBytes(abs(change.delta))
                let badge = change.kind == .new ? " [new]" : change.kind == .gone ? " [gone]" : ""
                print("  " + delta.padding(toLength: 12, withPad: " ", startingAt: 0) + diff.relativePath(change.path) + badge)
            }
            if diff.highlights.count > 15 { print("  … \(diff.highlights.count - 15) more") }
            if let png {
                let size = CGSize(width: 1400, height: 900)
                let view = TreemapBaseLayer(tileSet: TileSet(root: root, size: size, comparison: comparison), asynchronous: false)
                    .frame(width: size.width, height: size.height)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.cgImage,
                   let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    try data.write(to: URL(fileURLWithPath: (png as NSString).expandingTildeInPath))
                    print("Rendered Growth treemap → \(png)")
                }
            }
            if save { try store.save(root: root, stats: stats) }
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(1)
        }
    }

    /// Lists items MacDirStat's guide recognizes, biggest first.
    static func known(_ rawPath: String, minimumBytes: Int64) {
        let path = (rawPath as NSString).expandingTildeInPath
        do {
            let (root, _) = try DirectoryScanner().scan(path: path)
            var found: [(FileNode, KnowledgeEntry)] = []
            var stack: [(FileNode, String?)] = [(root, nil)]
            while let (node, parentEntry) = stack.popLast() {
                guard node.allocatedSize >= minimumBytes else { continue }
                let entry = KnowledgeBase.shared.entry(forPath: node.friendlyPath)
                if let entry, entry.id != parentEntry { found.append((node, entry)) }
                if node.isDirectory {
                    for child in node.children { stack.append((child, entry?.id ?? parentEntry)) }
                }
            }
            print("\(root.friendlyPath): \(found.count) known items ≥ \(formatBytes(minimumBytes))")
            for (node, entry) in found.sorted(by: { $0.0.allocatedSize > $1.0.allocatedSize }).prefix(30) {
                let mark = entry.safety == .safe ? "✅" : entry.safety == .costly ? "⚠️ " : "⛔"
                print("  \(mark) " + formatBytes(node.allocatedSize).padding(toLength: 10, withPad: " ", startingAt: 0)
                      + entry.name.padding(toLength: 34, withPad: " ", startingAt: 0) + node.friendlyPath)
            }
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(1)
        }
    }

    /// Lists big items nothing has used in a while.
    static func untouched(_ rawPath: String, minimumBytes: Int64, months: Int) {
        let path = (rawPath as NSString).expandingTildeInPath
        do {
            let (root, _) = try DirectoryScanner().scan(path: path)
            let filter = UntouchedFilter(minimumBytes: minimumBytes, months: months)
            let matches = filter.matches(in: root, measure: .onDisk)
            let total = matches.reduce(Int64(0)) { $0 + $1.allocatedSize }
            print("\(root.friendlyPath): \(matches.count) items ≥ \(formatBytes(minimumBytes)) unused for \(months)+ months · "
                  + "\(formatBytes(total)) on disk · frees ~\(formatBytes(matches.reduce(0) { $0 + $1.reclaimableSize }))")
            for node in matches.prefix(20) {
                print("  " + formatBytes(node.allocatedSize).padding(toLength: 10, withPad: " ", startingAt: 0)
                      + filter.describeUse(node).padding(toLength: 50, withPad: " ", startingAt: 0)
                      + node.friendlyPath + (node.isDirectory ? "/" : ""))
            }
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(1)
        }
    }

    /// Lists saved snapshots (optionally of one folder) and times loading the newest.
    static func history(_ rawPath: String?, database: URL) {
        do {
            let store = try HistoryStore(url: database)
            let root = rawPath.map { Firmlinks.shared.displayPath(($0 as NSString).expandingTildeInPath) }
            let snapshots = try store.snapshots(of: root)
            let size = (try? FileManager.default.attributesOfItem(atPath: database.path)[.size] as? Int64) ?? 0
            let wal = (try? FileManager.default.attributesOfItem(atPath: database.path + "-wal")[.size] as? Int64) ?? 0
            print("\(database.path): \(formatBytes(size + wal)) · \(try store.pathCount().formatted()) paths · \(snapshots.count) snapshots")
            for snapshot in snapshots.prefix(20) {
                print("  #\(snapshot.id)  \(snapshot.date.formatted(date: .abbreviated, time: .shortened))  "
                      + "\(snapshot.rootPath)  \(formatBytes(snapshot.onDisk))  \(snapshot.entryCount.formatted()) items")
            }
            if let newest = snapshots.first {
                let start = Date()
                let entries = try store.entries(of: newest.id)
                print(String(format: "Loaded #%lld (%d entries) in %.3f s", newest.id, entries.count, Date().timeIntervalSince(start)))
            }
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(1)
        }
    }

    /// Times both engines on the same folder, alternating to keep the file cache equally warm.
    static func bench(_ rawPath: String, runs: Int = 5) {
        let path = (rawPath as NSString).expandingTildeInPath
        do {
            _ = try runScan(path, engine: "fast") // warm the cache
            var times: [String: [Double]] = ["posix": [], "fast": []]
            var totals: [String: Int64] = [:]
            for _ in 0..<runs {
                for engine in ["posix", "fast"] {
                    let (root, stats) = try runScan(path, engine: engine)
                    times[engine]!.append(stats.duration)
                    totals[engine] = root.allocatedSize
                }
            }
            func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
            let posix = median(times["posix"]!), fast = median(times["fast"]!)
            print("Folder: \(path)   (\(runs) runs each, median)")
            print(String(format: "  posix (reference): %.3f s", posix))
            print(String(format: "  fast:              %.3f s   → %.1f× faster", fast, posix / fast))
            print("  totals match: \(totals["posix"] == totals["fast"] ? "yes" : "NO") (\(totals["fast"]! / 1024) KiB)")
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    @MainActor
    static func render(_ rawPath: String, to output: String, measure: SizeMeasure = .onDisk, color: ColorMode = .type,
                       flat: Bool = false, size: CGSize = CGSize(width: 1400, height: 900)) {
        let path = (rawPath as NSString).expandingTildeInPath
        do {
            let (root, _) = try DirectoryScanner().scan(path: path)
            let start = Date()
            let tileSet = TileSet(root: root, size: size, measure: measure, style: TileStyle(mode: color))
            let layoutTime = Date().timeIntervalSince(start)

            let cushions = flat ? nil : CushionRenderer.render(tileSet, scale: 2)
            let view = TreemapBaseLayer(tileSet: tileSet, cushions: cushions, asynchronous: false)
                .frame(width: size.width, height: size.height)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                FileHandle.standardError.write(Data("error: rendering failed\n".utf8))
                exit(1)
            }
            let outputURL = URL(fileURLWithPath: (output as NSString).expandingTildeInPath)
            try png.write(to: outputURL)
            print("Rendered \(tileSet.tiles.count) tiles (layout \(String(format: "%.0f", layoutTime * 1000)) ms) → \(outputURL.path)")
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
