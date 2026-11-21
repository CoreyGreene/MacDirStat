import SwiftUI

/// Everything in the zoomed folder, largest first, with expandable subfolders.
struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = model.treeVersion // redraw after cleanups
        let rows = model.visibleRows()
        let measure = model.measure
        let total = max(model.zoomRoot?.size(measure) ?? 1, 1)
        let nodeByID = Dictionary(rows.map { ($0.id, $0.node) }, uniquingKeysWith: { first, _ in first })
        let selectionBinding = Binding<Set<ObjectIdentifier>>(
            get: { Set(model.selectedNodes.map(\.id)) },
            set: { ids in
                // Keep the existing order (the last pick stays "primary"), then add new picks.
                var nodes = model.selectedNodes.filter { ids.contains($0.id) }
                for row in rows where ids.contains(row.id) && !nodes.contains(where: { $0 === row.node }) {
                    nodes.append(row.node)
                }
                model.selectedNodes = nodes
            }
        )

        @Bindable var bindable = model
        VStack(spacing: 0) {
            Picker("Sidebar", selection: $bindable.sidebarTab) {
                Text("Files").tag(AppModel.SidebarTab.files)
                if model.comparison != nil { Text("Changes").tag(AppModel.SidebarTab.changes) }
                Text("Big & Untouched").tag(AppModel.SidebarTab.untouched)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            Divider()
            if model.sidebarTab == .changes, let comparison = model.comparison {
                ChangesView(comparison: comparison)
            } else if model.sidebarTab == .untouched {
                UntouchedView()
            } else {
            SidebarHeader()
            Divider()
            if let zoomRoot = model.zoomRoot, zoomRoot.unreadable, zoomRoot.children.isEmpty {
                ContentUnavailableView {
                    Label("Couldn't read this folder", systemImage: "lock.fill")
                } description: {
                    Text("macOS blocked access. Grant Full Disk Access in System Settings and rescan.")
                } actions: {
                    Button("Open Full Disk Access Settings") { model.openFullDiskAccessSettings() }
                }
            } else {
                VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    List(selection: selectionBinding) {
                        ForEach(rows) { row in
                            OutlineRowView(row: row, total: total, measure: measure,
                                           isExpanded: model.expanded.contains(row.node.id)) {
                                model.toggleExpanded(row.node)
                            }
                        }
                    }
                    .listStyle(.inset)
                    .frame(maxHeight: .infinity)
                    .contextMenu(forSelectionType: ObjectIdentifier.self) { ids in
                        let nodes = rows.filter { ids.contains($0.id) }.map(\.node)
                        if !nodes.isEmpty { NodeMenu(nodes: nodes) }
                    } primaryAction: { ids in
                        if ids.count == 1, let id = ids.first, let node = nodeByID[id] {
                            model.open(node)
                        }
                    }
                    .onChange(of: model.revealToken) {
                        if let selection = model.selection {
                            withAnimation { proxy.scrollTo(selection.id, anchor: .center) }
                        }
                    }
                }
                Divider()
                HistoryPanel()
                }
            }
            }
        }
    }
}

private struct SidebarHeader: View {
    var body: some View {
        HStack(spacing: 6) {
            Text("Name")
            Spacer()
            Text("Share").frame(width: 60 + 6 + 52, alignment: .trailing)
            Text("Size").frame(width: 76, alignment: .trailing)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.leading, 34)
        .padding(.trailing, 18)
        .frame(height: 30)
    }
}

struct OutlineRowView: View {
    let row: OutlineRow
    let total: Int64
    let measure: SizeMeasure
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        let node = row.node
        let fraction = Double(node.size(measure)) / Double(total)

        HStack(spacing: 6) {
            Color.clear.frame(width: CGFloat(row.depth) * 14, height: 1)

            if node.isDirectory, !node.children.isEmpty {
                Button(action: toggle) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 12, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            } else {
                Color.clear.frame(width: 12, height: 1)
            }

            Image(systemName: node.kind == .symlink ? "arrow.turn.up.right" : node.category.symbol)
                .foregroundStyle(node.category.color)
                .frame(width: 16)

            Text(node.name)
                .lineLimit(1)
                .truncationMode(.middle)

            if let entry = KnowledgeBase.shared.entry(forPath: node.friendlyPath) {
                KnowledgeBadge(entry: entry)
            }
            if node.unreadable {
                Image(systemName: "lock.fill").foregroundStyle(.orange).help("Couldn't read this folder")
            }
            if node.isCloudPlaceholder {
                Image(systemName: "icloud").foregroundStyle(.secondary).help("Stored in iCloud, not on this Mac")
            }
            if node.isHardLinkDuplicate {
                Image(systemName: "link").foregroundStyle(.secondary).help("Hard link: its space is counted elsewhere")
            } else if node.sharesBlocks, node.reclaimableSize < node.allocatedSize {
                Image(systemName: "square.on.square.dashed").foregroundStyle(.secondary)
                    .help("Shares blocks with clones or hard links. Deleting it frees \(formatBytes(node.reclaimableSize)).")
            }

            Spacer(minLength: 8)

            SizeBar(fraction: fraction, color: node.category.color)
                .frame(width: 60, height: 6)
            Text(fraction.formatted(.percent.precision(.fractionLength(1))))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
            Text(formatBytes(node.size(measure)))
                .monospacedDigit()
                .frame(width: 76, alignment: .trailing)
        }
        .font(.callout)
        .help(helpText(for: node))
    }

    private func helpText(for node: FileNode) -> String {
        var lines = [node.friendlyPath,
                     "On disk: \(formatBytes(node.allocatedSize))",
                     "Reclaimable: \(formatBytes(node.reclaimableSize))",
                     "File size: \(formatBytes(node.logicalSize))"]
        if node.reclaimableSize < node.allocatedSize {
            lines.append("\(formatBytes(node.allocatedSize - node.reclaimableSize)) is shared with clones or hard links elsewhere,")
            lines.append("so deleting this frees only the reclaimable part.")
        }
        if node.isDirectory { lines.append("\(node.fileCount.formatted()) files") }
        return lines.joined(separator: "\n")
    }
}

private struct SizeBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: max(2, geometry.size.width * min(1, fraction)))
            }
        }
    }
}
