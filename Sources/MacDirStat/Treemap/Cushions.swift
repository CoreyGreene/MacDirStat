import AppKit
import CoreGraphics
import SwiftUI

/// Cushion treemaps (van Wijk & van de Wetering, 1999), the shading WinDirStat made famous.
///
/// Every folder adds a parabolic "ridge" in x and y across its rectangle; a file's surface is the sum of its
/// ancestors' ridges plus its own. Lighting that surface from the top-left makes each block look like a pillow,
/// and the nesting shows up as larger bumps, so folder structure is visible without borders.
/// Rendered per pixel into a bitmap, off the main thread.
enum CushionRenderer {
    /// Close to WinDirStat's defaults, brightened for the darker background.
    struct Options: Sendable {
        var height = 0.30 // ridge height at the top level
        var falloff = 0.91 // each level's ridges are this much lower than their parent's
        var ambient = 0.25 // light that reaches surfaces facing away
        var brightness = 1.45 // overall gain on the base color
        var light = (x: -1.0, y: -1.0, z: 10.0) // from the top-left, screen coordinates (y down)
    }

    /// Surface z = a·x² + b·x + c·y² + d·y, in pixel units.
    private struct Surface {
        var a = 0.0, b = 0.0, c = 0.0, d = 0.0

        func addingRidge(_ r: CGRect, height h: Double) -> Surface {
            var s = self
            let w = Double(r.width), ht = Double(r.height)
            if w > 0 {
                s.a -= 4 * h / w
                s.b += 4 * h * Double(r.minX + r.maxX) / w
            }
            if ht > 0 {
                s.c -= 4 * h / ht
                s.d += 4 * h * Double(r.minY + r.maxY) / ht
            }
            return s
        }
    }

    /// One bitmap of `tileSet` at `scale` pixels per point, or nil if the set is empty.
    static func render(_ tileSet: TileSet, scale: CGFloat, options: Options = Options()) -> CGImage? {
        let width = Int((tileSet.size.width * scale).rounded())
        let height = Int((tileSet.size.height * scale).rounded())
        guard width > 0, height > 0, !tileSet.tiles.isEmpty else { return nil }

        let background = rgb(TreemapBaseLayer.background)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let length = sqrt(options.light.x * options.light.x + options.light.y * options.light.y
                          + options.light.z * options.light.z)
        let lx = options.light.x / length, ly = options.light.y / length, lz = options.light.z / length
        let diffuse = 1 - options.ambient
        var colorCache: [Color: (Double, Double, Double)] = [:]
        func resolved(_ color: Color) -> (Double, Double, Double) {
            if let cached = colorCache[color] { return cached }
            let value = rgb(color)
            colorCache[color] = value
            return value
        }

        pixels.withUnsafeMutableBufferPointer { buffer in
            let out = buffer.baseAddress!
            for i in 0..<(width * height) {
                out[i * 4] = UInt8(background.0 * 255)
                out[i * 4 + 1] = UInt8(background.1 * 255)
                out[i * 4 + 2] = UInt8(background.2 * 255)
            }

            var surfaces: [Surface] = [] // by depth: the surface each folder passes to its children
            for (index, tile) in tileSet.tiles.enumerated() {
                let rect = tile.rect.applying(CGAffineTransform(scaleX: scale, y: scale))
                let parent = tile.depth == 0 ? Surface() : surfaces[min(tile.depth, surfaces.count) - 1]
                let surface = parent.addingRidge(rect, height: options.height * pow(options.falloff, Double(tile.depth)))
                if surfaces.count > tile.depth { surfaces.removeSubrange(tile.depth...) }
                surfaces.append(surface)
                guard let base = baseColor(of: tile, at: index, in: tileSet, background: background, resolved: resolved)
                else { continue } // folder: its children cover it; gaps show the background

                let x0 = max(0, Int(rect.minX.rounded())), x1 = min(width, Int(rect.maxX.rounded()))
                let y0 = max(0, Int(rect.minY.rounded())), y1 = min(height, Int(rect.maxY.rounded()))
                guard x0 < x1, y0 < y1 else { continue }
                for y in y0..<y1 {
                    let ny = -(2 * surface.c * (Double(y) + 0.5) + surface.d)
                    let row = y * width
                    for x in x0..<x1 {
                        let nx = -(2 * surface.a * (Double(x) + 0.5) + surface.b)
                        let cosine = (nx * lx + ny * ly + lz) / (nx * nx + ny * ny + 1).squareRoot()
                        let light = (options.ambient + diffuse * max(0, cosine)) * options.brightness
                        let p = (row + x) * 4
                        out[p] = channel(base.0 * light)
                        out[p + 1] = channel(base.1 * light)
                        out[p + 2] = channel(base.2 * light)
                    }
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// The fill for a tile, or nil for folders (drawn by their children).
    private static func baseColor(of tile: TreemapTile, at index: Int, in tileSet: TileSet,
                                  background: (Double, Double, Double),
                                  resolved: (Color) -> (Double, Double, Double)) -> (Double, Double, Double)? {
        if case .folder = tile.kind { return nil }
        if let custom = tileSet.customColors { return resolved(custom[index]) }
        switch tile.kind {
        case .file:
            let color = resolved(tile.node.category.color)
            guard tile.node.isCloudPlaceholder else { return color }
            // iCloud-only: faint, as in the flat drawing (35% over the background).
            return (color.0 * 0.35 + background.0 * 0.65,
                    color.1 * 0.35 + background.1 * 0.65,
                    color.2 * 0.35 + background.2 * 0.65)
        case .collapsedFolder: return resolved(TreemapBaseLayer.collapsedFolderColor)
        case .smallItems: return resolved(TreemapBaseLayer.smallItemsColor)
        case .folder: return nil
        }
    }

    private static func channel(_ value: Double) -> UInt8 {
        UInt8(max(0, min(255, value * 255)))
    }

    private static func rgb(_ color: Color) -> (Double, Double, Double) {
        guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return (0.5, 0.5, 0.5) }
        let alpha = Double(srgb.alphaComponent)
        // Translucent colors are blended over the background, as the flat drawing does.
        let bg = 0.10 * (1 - alpha)
        return (Double(srgb.redComponent) * alpha + bg, Double(srgb.greenComponent) * alpha + bg,
                Double(srgb.blueComponent) * alpha + bg)
    }
}
