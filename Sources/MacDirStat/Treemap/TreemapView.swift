import SwiftUI

/// Draws the tiles. Equatable on the tile set's identity so hover/selection changes don't redraw it.
struct TreemapBaseLayer: View, Equatable {
    let tileSet: TileSet
    var asynchronous = true

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.tileSet === rhs.tileSet }

    static let background = Color(white: 0.10)
    static let collapsedFolderColor = Color(white: 0.52)
    static let smallItemsColor = Color(white: 0.36)

    var body: some View {
        Canvas(rendersAsynchronously: asynchronous) { context, _ in
            for tile in tileSet.tiles {
                switch tile.kind {
                case .folder:
                    context.fill(Path(tile.rect), with: .color(Self.background))
                case .file:
                    let node = tile.node
                    if node.isCloudPlaceholder {
                        shade(tile.rect, node.category.color.opacity(0.35), in: &context)
                        hatch(tile.rect, .white.opacity(0.45), in: &context)
                    } else {
                        shade(tile.rect, node.category.color, in: &context)
                        if node.sharesBlocks, node.reclaimableSize * 2 < node.allocatedSize {
                            hatch(tile.rect, .black.opacity(0.35), in: &context)
                        }
                    }
                case .collapsedFolder:
                    shade(tile.rect, Self.collapsedFolderColor, in: &context)
                case .smallItems:
                    shade(tile.rect, Self.smallItemsColor, in: &context)
                }
            }
        }
        .background(Self.background)
    }

    /// Diagonal stripes: shared blocks (clones / hard links), or iCloud-only when dimmed.
    private func hatch(_ rect: CGRect, _ color: Color, in context: inout GraphicsContext) {
        guard rect.width >= 6, rect.height >= 6 else { return }
        var clipped = context
        clipped.clip(to: Path(rect))
        var stripes = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            stripes.move(to: CGPoint(x: x, y: rect.maxY))
            stripes.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += 5
        }
        clipped.stroke(stripes, with: .color(color), lineWidth: 1)
    }

    /// Solid fill plus a diagonal light-to-dark gradient, a cheap stand-in for WinDirStat's cushions.
    private func shade(_ rect: CGRect, _ color: Color, in context: inout GraphicsContext) {
        let r = rect.width > 3 && rect.height > 3 ? rect.insetBy(dx: 0.5, dy: 0.5) : rect
        let path = Path(r)
        context.fill(path, with: .color(color))
        guard r.width >= 4, r.height >= 4 else { return }
        context.fill(path, with: .linearGradient(
            Gradient(colors: [.white.opacity(0.30), .clear, .black.opacity(0.35)]),
            startPoint: CGPoint(x: r.minX, y: r.minY),
            endPoint: CGPoint(x: r.maxX, y: r.maxY)))
    }
}

/// Hover and selection outlines, drawn on top of the tiles.
struct TreemapOverlay: View {
    let hover: CGRect?
    let selection: [CGRect]

    var body: some View {
        Canvas { context, _ in
            if let hover {
                context.stroke(Path(hover.insetBy(dx: 0.5, dy: 0.5)), with: .color(.white.opacity(0.9)), lineWidth: 1)
            }
            for rect in selection {
                let path = Path(rect.insetBy(dx: 1, dy: 1))
                context.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 4)
                context.stroke(path, with: .color(.yellow), lineWidth: 2)
            }
        }
    }
}

struct TreemapView: View {
    @Environment(AppModel.self) private var model
    @State private var tileSet = TileSet.empty
    @State private var hoverTile: TreemapTile?

    private struct LayoutKey: Equatable {
        let size: CGSize
        let root: ObjectIdentifier?
        let measure: SizeMeasure
        let treeVersion: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                ZStack {
                    TreemapBaseLayer(tileSet: tileSet).equatable()
                    TreemapOverlay(hover: hoverTile?.rect,
                                   selection: model.selectedNodes.compactMap { tileSet.rect(for: $0) })
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): hoverTile = tileSet.hit(point)
                    case .ended: hoverTile = nil
                    }
                }
                .onTapGesture(count: 2) { point in
                    if let tile = tileSet.hit(point) { model.drillDown(toward: tile.node) }
                }
                .onTapGesture { point in
                    if let tile = tileSet.hit(point) {
                        model.selectFromTreemap(tile.node, extending: NSEvent.modifierFlags.contains(.command))
                    }
                }
                .contextMenu {
                    if let node = hoverTile?.node {
                        // Right-clicking part of a multi-selection acts on all of it.
                        if model.selectedNodes.count > 1, model.selectedNodes.contains(where: { $0 === node }) {
                            NodeMenu(nodes: model.selectedNodes)
                        } else {
                            NodeMenu(node: node)
                        }
                    }
                }
                .task(id: LayoutKey(size: geometry.size, root: model.zoomRoot?.id, measure: model.measure,
                                    treeVersion: model.treeVersion)) {
                    hoverTile = nil
                    if let root = model.zoomRoot {
                        tileSet = TileSet(root: root, size: geometry.size, measure: model.measure)
                    } else {
                        tileSet = .empty
                    }
                }
            }
            HoverInfoBar(tile: hoverTile, total: model.zoomRoot?.size(model.measure) ?? 0, measure: model.measure)
        }
    }
}

private struct HoverInfoBar: View {
    let tile: TreemapTile?
    let total: Int64
    let measure: SizeMeasure

    var body: some View {
        HStack(spacing: 8) {
            if let tile {
                let (bytes, title) = describe(tile)
                Image(systemName: symbol(for: tile)).foregroundStyle(tile.node.category.color)
                Text(title).fontWeight(.medium)
                Text(formatBytes(bytes)).monospacedDigit()
                if total > 0 {
                    Text((Double(bytes) / Double(total)).formatted(.percent.precision(.fractionLength(1))))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                if tile.kind == .file, tile.node.isCloudPlaceholder {
                    Label("iCloud only", systemImage: "icloud").foregroundStyle(.secondary)
                } else if tile.kind == .file, tile.node.sharesBlocks, measure != .reclaimable {
                    Label("\(formatBytes(tile.node.reclaimableSize)) reclaimable", systemImage: "square.on.square.dashed")
                        .foregroundStyle(.secondary)
                        .help("Shares blocks with clones or hard links; deleting it frees only this much.")
                }
                Text(tile.node.friendlyPath).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            } else {
                Text("Hover a block to see what it is · click to select · double-click to zoom in")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(.bar)
    }

    private func describe(_ tile: TreemapTile) -> (Int64, String) {
        if case let .smallItems(count, bytes) = tile.kind {
            return (bytes, "\(count.formatted()) smaller items in \(tile.node.displayName)")
        }
        return (tile.node.size(measure), tile.node.displayName)
    }

    private func symbol(for tile: TreemapTile) -> String {
        if case .smallItems = tile.kind { return "square.grid.3x3" }
        return tile.node.category.symbol
    }
}

struct LegendBar: View {
    var body: some View {
        HStack(spacing: 14) {
            ForEach(FileCategory.legend) { category in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(category.color).frame(width: 10, height: 10)
                    Text(category.label)
                }
            }
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(TreemapBaseLayer.smallItemsColor).frame(width: 10, height: 10)
                Text("Many small items")
            }
            HStack(spacing: 4) {
                HatchSwatch(fill: FileCategory.other.color, stripe: .black.opacity(0.4))
                Text("Shared (clones / hard links)")
            }
            .help("Striped blocks share most of their space with other files. Deleting one frees little.")
            HStack(spacing: 4) {
                HatchSwatch(fill: FileCategory.other.color.opacity(0.35), stripe: .white.opacity(0.6))
                Text("iCloud only")
            }
            .help("Stored in iCloud, not on this Mac. Visible when sizing by File Size.")
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 24)
    }
}

private struct HatchSwatch: View {
    let fill: Color
    let stripe: Color

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(rect), with: .color(fill))
            var stripes = Path()
            var x = -size.height
            while x < size.width {
                stripes.move(to: CGPoint(x: x, y: size.height))
                stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 3
            }
            context.stroke(stripes, with: .color(stripe), lineWidth: 1)
        }
        .frame(width: 10, height: 10)
        .clipShape(RoundedRectangle(cornerRadius: 2))
    }
}
