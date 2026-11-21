import SwiftUI

/// "Big & untouched": large items nothing has used in a while. Lists the top-most matches (an old
/// project folder is one row, not its files); the treemap dims everything else.
struct UntouchedView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let matches = model.untouchedMatches()
        let measure = model.measure
        let total = matches.reduce(Int64(0)) { $0 + $1.size(measure) }
        let reclaimable = matches.reduce(Int64(0)) { $0 + $1.reclaimableSize }
        let ids = Set(matches.map(\.id))
        let selection = Binding<Set<ObjectIdentifier>>(
            get: { Set(model.selectedNodes.map(\.id)).intersection(ids) },
            set: { picked in model.selectedNodes = matches.filter { picked.contains($0.id) } }
        )

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Picker("At least", selection: $model.untouchedFilter.minimumBytes) {
                        ForEach(UntouchedFilter.sizeChoices, id: \.self) { Text(formatBytes($0)).tag($0) }
                    }
                    .fixedSize()
                    Picker("unused for", selection: $model.untouchedFilter.months) {
                        ForEach(UntouchedFilter.monthChoices, id: \.self) { months in
                            Text(months % 12 == 0 ? "\(months / 12) year\(months == 12 ? "" : "s")" : "\(months) months").tag(months)
                        }
                    }
                    .fixedSize()
                }
                .font(.callout)
                Text(matches.isEmpty
                     ? "Nothing that big has gone unused that long."
                     : "\(matches.count) item\(matches.count == 1 ? "" : "s") · \(formatBytes(total)) · frees ~\(formatBytes(reclaimable))")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                Text("\u{201C}Used\u{201D} means read or written by anything, including backups and build tools, so this errs on the side of caution. Apps count from when you last opened them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()

            List(matches, selection: selection) { node in
                UntouchedRow(node: node, measure: measure, rootPath: model.scanRoot?.friendlyPath ?? "",
                             use: model.untouchedFilter.describeUse(node))
            }
            .listStyle(.inset)
            .frame(maxHeight: .infinity)
            .contextMenu(forSelectionType: ObjectIdentifier.self) { picked in
                let nodes = matches.filter { picked.contains($0.id) }
                if !nodes.isEmpty { NodeMenu(nodes: nodes) }
            } primaryAction: { picked in
                if let node = matches.first(where: { picked.contains($0.id) }) { model.revealInFinder(node) }
            }
        }
    }
}

private struct UntouchedRow: View {
    let node: FileNode
    let measure: SizeMeasure
    let rootPath: String
    let use: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: node.category.symbol).foregroundStyle(node.category.color).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).lineLimit(1).truncationMode(.middle)
                Text(relativeParent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(formatBytes(node.size(measure))).monospacedDigit()
                Text(use).font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .help("\(node.friendlyPath)\n\(use.prefix(1).uppercased() + use.dropFirst())\nLast modified: \(AgeBuckets.describe(node.isDirectory ? node.newestModified : node.modified))")
    }

    private var relativeParent: String {
        let parent = (node.friendlyPath as NSString).deletingLastPathComponent
        guard parent.hasPrefix(rootPath), parent.count > rootPath.count else { return parent }
        return String(parent.dropFirst(rootPath.count + 1))
    }
}
