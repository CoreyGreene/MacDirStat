import CoreGraphics
import SwiftUI

struct TreemapTile {
    enum Kind: Equatable {
        case file
        /// A folder whose children are drawn inside it.
        case folder
        /// A folder too small to subdivide; drawn as one solid block.
        case collapsedFolder
        /// Many items too small to draw individually, lumped into one block. `node` is their parent.
        case smallItems(count: Int, bytes: Int64)
    }

    let node: FileNode
    let rect: CGRect
    let depth: Int
    let kind: Kind
}

/// Squarified treemap layout (Bruls, Huizing & van Wijk, 2000).
enum TreemapLayout {
    /// Lays out `root` in `bounds`. Tiles come out parent-before-children, so the last tile
    /// containing a point is the deepest one under it.
    static func tiles(for root: FileNode, in bounds: CGRect, measure: SizeMeasure = .onDisk,
                      minTileArea: Double = 12) -> [TreemapTile] {
        var out: [TreemapTile] = []
        out.reserveCapacity(8_192)
        place(root, rect: bounds, depth: 0, measure: measure, minArea: minTileArea, into: &out)
        return out
    }

    private static func place(_ node: FileNode, rect: CGRect, depth: Int, measure: SizeMeasure, minArea: Double,
                              into out: inout [TreemapTile]) {
        guard rect.width >= 0.5, rect.height >= 0.5 else { return }
        guard node.isDirectory else {
            out.append(TreemapTile(node: node, rect: rect, depth: depth, kind: .file))
            return
        }

        // A 1pt inset per folder level lets the dark background show folder boundaries.
        let inner = depth == 0 ? rect : rect.insetBy(dx: 1, dy: 1)
        let childTotal = node.children.reduce(Int64(0)) { $0 + $1.size(measure) }
        guard !node.children.isEmpty, childTotal > 0, inner.width >= 3, inner.height >= 3 else {
            out.append(TreemapTile(node: node, rect: rect, depth: depth, kind: .collapsedFolder))
            return
        }
        out.append(TreemapTile(node: node, rect: rect, depth: depth, kind: .folder))

        let area = Double(inner.width * inner.height)
        let scale = area / Double(childTotal)

        // Children are sorted by on-disk size, which isn't the same order for other measures, so check them all.
        var items: [(value: Double, node: FileNode?)] = []
        var shownBytes: Int64 = 0
        for child in node.children {
            let bytes = child.size(measure)
            let value = Double(bytes) * scale
            if value < minArea { continue }
            items.append((value, child))
            shownBytes += bytes
        }
        let restCount = node.children.count - items.count
        let restBytes = childTotal - shownBytes
        if restCount > 0, restBytes > 0 {
            items.append((Double(restBytes) * scale, nil))
        }
        items.sort { $0.value > $1.value }

        let rects = squarify(items.map(\.value), in: inner)
        for (item, itemRect) in zip(items, rects) {
            if let child = item.node {
                place(child, rect: itemRect, depth: depth + 1, measure: measure, minArea: minArea, into: &out)
            } else {
                out.append(TreemapTile(node: node, rect: itemRect, depth: depth + 1,
                                       kind: .smallItems(count: restCount, bytes: restBytes)))
            }
        }
    }

    /// `values` must be sorted descending and sum to the area of `rect`.
    static func squarify(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var result: [CGRect] = []
        result.reserveCapacity(values.count)
        var remaining = rect
        var i = 0

        while i < values.count {
            let vertical = remaining.width >= remaining.height // lay a column down the left side
            let side = Double(min(remaining.width, remaining.height))
            guard side > 0 else {
                while i < values.count { result.append(CGRect(origin: remaining.origin, size: .zero)); i += 1 }
                break
            }

            // Grow the row while it keeps the tiles closer to square.
            var sum = values[i]
            var j = i + 1
            var bestRatio = worstRatio(sum: sum, largest: values[i], smallest: values[i], side: side)
            while j < values.count {
                let candidateSum = sum + values[j]
                let ratio = worstRatio(sum: candidateSum, largest: values[i], smallest: values[j], side: side)
                if ratio > bestRatio { break }
                sum = candidateSum
                bestRatio = ratio
                j += 1
            }

            let thickness = sum / side
            if vertical {
                var y = remaining.minY
                for k in i..<j {
                    let height = CGFloat(values[k] / thickness)
                    result.append(CGRect(x: remaining.minX, y: y, width: CGFloat(thickness), height: height))
                    y += height
                }
                remaining = CGRect(x: remaining.minX + CGFloat(thickness), y: remaining.minY,
                                   width: max(0, remaining.width - CGFloat(thickness)), height: remaining.height)
            } else {
                var x = remaining.minX
                for k in i..<j {
                    let width = CGFloat(values[k] / thickness)
                    result.append(CGRect(x: x, y: remaining.minY, width: width, height: CGFloat(thickness)))
                    x += width
                }
                remaining = CGRect(x: remaining.minX, y: remaining.minY + CGFloat(thickness),
                                   width: remaining.width, height: max(0, remaining.height - CGFloat(thickness)))
            }
            i = j
        }
        return result
    }

    private static func worstRatio(sum: Double, largest: Double, smallest: Double, side: Double) -> Double {
        let sum2 = sum * sum
        let side2 = side * side
        return max(side2 * largest / sum2, sum2 / (side2 * smallest))
    }
}

/// A laid-out treemap plus lookups for hit testing and highlighting.
final class TileSet: @unchecked Sendable { // immutable after init
    let tiles: [TreemapTile]
    let size: CGSize
    let measure: SizeMeasure
    let style: TileStyle
    /// Per-tile colors for the Growth, Age and Last Used lenses (nil for Type colors).
    let customColors: [Color]?
    /// Per-tile: dimmed because it's outside the highlighted items (nil when nothing is highlighted).
    let dimmed: [Bool]?
    var comparison: Comparison? { style.comparison }
    private let indexByNode: [ObjectIdentifier: Int]

    static let empty = TileSet(tiles: [], size: .zero, measure: .onDisk)

    init(tiles: [TreemapTile], size: CGSize, measure: SizeMeasure, style: TileStyle = TileStyle()) {
        self.tiles = tiles
        self.size = size
        self.measure = measure
        self.style = style
        let usesCustomColors = style.mode != .type && (style.mode != .growth || style.comparison != nil)
        customColors = usesCustomColors ? tiles.map { tile in
            if case .folder = tile.kind { return .clear }
            return style.color(for: tile) ?? .clear
        } : nil
        dimmed = style.highlight == nil ? nil : tiles.map { tile in
            if case .folder = tile.kind { return false }
            return style.isDimmed(tile)
        }
        var index: [ObjectIdentifier: Int] = [:]
        index.reserveCapacity(tiles.count)
        for (i, tile) in tiles.enumerated() {
            if case .smallItems = tile.kind { continue }
            index[tile.node.id] = i
        }
        indexByNode = index
    }

    convenience init(root: FileNode, size: CGSize, measure: SizeMeasure = .onDisk, style: TileStyle = TileStyle()) {
        guard size.width >= 2, size.height >= 2 else { self.init(tiles: [], size: size, measure: measure); return }
        self.init(tiles: TreemapLayout.tiles(for: root, in: CGRect(origin: .zero, size: size), measure: measure),
                  size: size, measure: measure, style: style)
    }

    /// Growth colors for `comparison` (or Type colors when nil).
    convenience init(root: FileNode, size: CGSize, measure: SizeMeasure = .onDisk, comparison: Comparison?) {
        self.init(root: root, size: size, measure: measure,
                  style: TileStyle(mode: comparison == nil ? .type : .growth, comparison: comparison))
    }

    /// The deepest tile under `point`.
    func hit(_ point: CGPoint) -> TreemapTile? {
        tiles.last { $0.rect.contains(point) }
    }

    /// The tile for `node`, or for its nearest drawn ancestor if it was too small to draw.
    func rect(for node: FileNode) -> CGRect? {
        var current: FileNode? = node
        while let candidate = current {
            if let i = indexByNode[candidate.id] { return tiles[i].rect }
            current = candidate.parent
        }
        return nil
    }
}
