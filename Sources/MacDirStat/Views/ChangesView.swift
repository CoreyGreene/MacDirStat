import SwiftUI

/// What grew and shrank between two scans: only where each change actually happened, biggest first.
struct ChangesView: View {
    @Environment(AppModel.self) private var model
    let comparison: Comparison

    var body: some View {
        let diff = comparison.diff
        let largest = max(diff.highlights.map { abs($0.delta) }.max() ?? 1, 1)

        VStack(spacing: 0) {
            header(diff)
            Divider()
            if diff.highlights.isEmpty {
                ContentUnavailableView("No changes of 1 MB or more",
                                       systemImage: "checkmark.circle",
                                       description: Text("Nothing in this folder grew or shrank by at least 1 MB since then."))
            } else {
                List(ChangeNode.roots(of: diff), children: \.children) { node in
                    ChangeRow(change: node.change, relativePath: node.label, largest: largest)
                        .contentShape(Rectangle())
                        .onTapGesture { model.reveal(node.change) }
                }
                .listStyle(.inset)
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func header(_ diff: SnapshotDiff) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.callout.weight(.semibold))
                Spacer()
                Button("Done") { model.endComparison() }
                    .controlSize(.small)
            }
            if let total = diff.total {
                HStack(spacing: 6) {
                    Text(ChangeRow.describe(total.delta))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(ChangeRow.color(total.delta))
                        .monospacedDigit()
                    Text("\(formatBytes(total.before ?? 0)) → \(formatBytes(total.after ?? 0)) \(diff.measure.label.lowercased())")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .font(.callout)
            }
            Text("Where things changed by 1 MB or more. Expand a row for its breakdown; click to find it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var title: String {
        let since = comparison.baseline.date.formatted(date: .abbreviated, time: .shortened)
        if let newer = comparison.newer {
            return "\(since) → \(newer.date.formatted(date: .abbreviated, time: .shortened))"
        }
        return "Since \(since)"
    }
}

/// A row in the Changes list: a top-level change, expandable to the changes inside it.
struct ChangeNode: Identifiable {
    let change: SnapshotDiff.Change
    /// Full relative path for top-level rows; just the name for rows inside another.
    let label: String
    let children: [ChangeNode]?
    var id: String { change.path }

    static func roots(of diff: SnapshotDiff) -> [ChangeNode] {
        diff.highlights.map { node(for: $0, label: diff.relativePath($0.path), in: diff) }
    }

    private static func node(for change: SnapshotDiff.Change, label: String, in diff: SnapshotDiff) -> ChangeNode {
        let inside = diff.children(of: change)
        return ChangeNode(change: change, label: label,
                          children: inside.isEmpty ? nil : inside.map {
                              node(for: $0, label: ($0.path as NSString).lastPathComponent, in: diff)
                          })
    }
}

private struct ChangeRow: View {
    let change: SnapshotDiff.Change
    let relativePath: String
    let largest: Int64

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: change.isDirectory ? "folder.fill" : "doc")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(relativePath.isEmpty ? "(this folder)" : relativePath)
                        .lineLimit(1)
                        .truncationMode(.head)
                    badge
                }
                Text("\(change.before.map(formatBytes) ?? "—") → \(change.after.map(formatBytes) ?? "—")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            GeometryReader { geometry in
                Capsule()
                    .fill(Self.color(change.delta).opacity(0.7))
                    .frame(width: max(2, geometry.size.width * Double(abs(change.delta)) / Double(largest)))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(width: 50, height: 6)
            Text(Self.describe(change.delta))
                .foregroundStyle(Self.color(change.delta))
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
        }
        .font(.callout)
        .help(change.path)
    }

    @ViewBuilder private var badge: some View {
        switch change.kind {
        case .new:
            Text("NEW").font(.caption2.weight(.bold)).padding(.horizontal, 4)
                .background(Color.red.opacity(0.2), in: Capsule())
                .help("Not in the earlier scan: it's new, or was under 1 MB then.")
        case .gone:
            Text("GONE").font(.caption2.weight(.bold)).padding(.horizontal, 4)
                .background(Color.blue.opacity(0.2), in: Capsule())
                .help("No longer there.")
        default:
            EmptyView()
        }
    }

    static func describe(_ delta: Int64) -> String {
        delta == 0 ? "no change" : (delta > 0 ? "+" : "−") + formatBytes(abs(delta))
    }

    static func color(_ delta: Int64) -> Color {
        delta > 0 ? GrowthPalette.grew : delta < 0 ? GrowthPalette.shrank : .secondary
    }
}

/// Colors for the treemap's Growth mode.
enum GrowthPalette {
    static let unchanged = Color(white: 0.42)
    static let grew = Color(red: 0.92, green: 0.30, blue: 0.26)
    static let shrank = Color(red: 0.25, green: 0.52, blue: 0.95)
    static let new = Color(red: 1.0, green: 0.42, blue: 0.10)

    /// `own` is false when the color is borrowed from a folder above the block: then the tint is only as
    /// strong as that folder's change relative to its size, so a small change in a huge folder stays gray.
    static func color(for change: SnapshotDiff.Change?, own: Bool = true) -> Color {
        guard let change, change.delta != 0 else { return unchanged }
        if !own, change.kind == .new { return new.opacity(0.85) }
        let strength = min(1, (own ? 0.3 : 0) + change.intensity * 2)
        switch change.kind {
        case .new: return new
        case .grew: return unchanged.mix(with: grew, by: strength)
        case .shrank: return unchanged.mix(with: shrank, by: strength)
        case .gone: return unchanged
        }
    }
}
