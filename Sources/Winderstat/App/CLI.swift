import AppKit
import SwiftUI

/// Command-line helpers for checking scan results against `du` and rendering the treemap to a PNG.
enum CLI {
    static func runScan(_ path: String, engine: String) throws -> (FileNode, ScanStats) {
        engine == "posix" ? try POSIXScanner().scan(path: path) : try DirectoryScanner().scan(path: path)
    }

    static func scan(_ rawPath: String, engine: String = "fast") {
        let path = (rawPath as NSString).expandingTildeInPath
        do {
            let (root, stats) = try runScan(path, engine: engine)
            print("Engine:   \(engine == "posix" ? "posix (reference)" : "fast (getattrlistbulk, parallel)")")
            print("Scanned:  \(root.path)")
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
    static func render(_ rawPath: String, to output: String, measure: SizeMeasure = .onDisk,
                       size: CGSize = CGSize(width: 1400, height: 900)) {
        let path = (rawPath as NSString).expandingTildeInPath
        do {
            let (root, _) = try DirectoryScanner().scan(path: path)
            let start = Date()
            let tileSet = TileSet(root: root, size: size, measure: measure)
            let layoutTime = Date().timeIntervalSince(start)

            let view = TreemapBaseLayer(tileSet: tileSet, asynchronous: false)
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
