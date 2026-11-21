import AppKit
import SwiftUI

/// Command-line helpers for checking scan results against `du` and rendering the treemap to a PNG.
enum CLI {
    static func scan(_ rawPath: String) {
        let path = (rawPath as NSString).expandingTildeInPath
        do {
            let (root, stats) = try DirectoryScanner().scan(path: path)
            print("Scanned:  \(root.path)")
            print("On disk:  \(root.allocatedSize / 1024) KiB (\(formatBytes(root.allocatedSize)))   ← compare with `du -sk`")
            print("Logical:  \(formatBytes(root.logicalSize))")
            print("Files:    \(stats.files)   Folders: \(stats.directories)   Time: \(String(format: "%.2f", stats.duration))s")
            print("Unreadable folders: \(stats.unreadablePaths.count)   Hard-link duplicates: \(stats.hardLinkDuplicates)   "
                + "iCloud-only: \(stats.cloudPlaceholders)   Other volumes skipped: \(stats.otherVolumesSkipped)")
            print("\nLargest items:")
            for child in root.children.prefix(15) {
                let kib = String(child.allocatedSize / 1024)
                let pad = String(repeating: " ", count: max(0, 12 - kib.count))
                print("\(pad)\(kib) KiB  \(child.name)\(child.isDirectory ? "/" : "")")
            }
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    @MainActor
    static func render(_ rawPath: String, to output: String, size: CGSize = CGSize(width: 1400, height: 900)) {
        let path = (rawPath as NSString).expandingTildeInPath
        do {
            let (root, _) = try DirectoryScanner().scan(path: path)
            let start = Date()
            let tileSet = TileSet(root: root, size: size)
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
