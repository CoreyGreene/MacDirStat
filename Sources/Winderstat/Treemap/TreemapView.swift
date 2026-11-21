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
                    shade(tile.rect, tile.node.category.color, in: &context)
                case .collapsedFolder:
                    shade(tile.rect, Self.collapsedFolderColor, in: &context)
                case .smallItems:
                    shade(tile.rect, Self.smallItemsColor, in: &context)
                }
            }
        }
        .background(Self.background)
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
    let selection: CGRect?

    var body: some View {
        Canvas { context, _ in
            if let hover {
                context.stroke(Path(hover.insetBy(dx: 0.5, dy: 0.5)), with: .color(.white.opacity(0.9)), lineWidth: 1)
            }
            if let selection {
                let path = Path(selection.insetBy(dx: 1, dy: 1))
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
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                ZStack {
                    TreemapBaseLayer(tileSet: tileSet).equatable()
                    TreemapOverlay(hover: hoverTile?.rect,
                                   selection: model.selection.flatMap { tileSet.rect(for: $0) })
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
                    if let tile = tileSet.hit(point) { model.selectFromTreemap(tile.node) }
                }
                .contextMenu {
                    if let node = hoverTile?.node { NodeMenu(node: node) }
                }
                .task(id: LayoutKey(size: geometry.size, root: model.zoomRoot?.id)) {
                    hoverTile = nil
                    if let root = model.zoomRoot {
                        tileSet = TileSet(root: root, size: geometry.size)
                    } else {
                        tileSet = .empty
                    }
                }
            }
            HoverInfoBar(tile: hoverTile, total: model.zoomRoot?.allocatedSize ?? 0)
        }
    }
}

private struct HoverInfoBar: View {
    let tile: TreemapTile?
    let total: Int64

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
                Text(tile.node.path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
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
        return (tile.node.allocatedSize, tile.node.displayName)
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
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 24)
    }
}
