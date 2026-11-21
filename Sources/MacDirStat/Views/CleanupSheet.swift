import SwiftUI

/// Confirms a move to the Trash: what goes, what doesn't (and why), warnings to acknowledge, and how
/// much space emptying the Trash would really free.
struct CleanupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let plan: CleanupPlan
    @State private var acknowledged = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "trash").font(.title).foregroundStyle(.secondary)
                Text(title).font(.title3.weight(.semibold))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(plan.items) { item in
                        ItemRow(node: item.node, warnings: item.warnings)
                    }
                    if !plan.blocked.isEmpty {
                        Text(plan.items.isEmpty ? "Can't be moved:" : "Won't be moved:")
                            .font(.headline)
                            .padding(.top, plan.items.isEmpty ? 0 : 6)
                        ForEach(plan.blocked) { blocked in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "lock.fill").foregroundStyle(.red)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(blocked.node.displayName).fontWeight(.medium)
                                    Text(blocked.reason).font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 280)

            if !plan.items.isEmpty {
                summary
                if plan.hasWarnings {
                    Toggle("I've read the warnings above", isOn: $acknowledged)
                }
            }

            HStack {
                Spacer()
                Button(plan.items.isEmpty ? "OK" : "Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if !plan.items.isEmpty {
                    Button("Move to Trash", role: .destructive) {
                        dismiss()
                        model.performCleanup(plan)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(plan.hasWarnings && !acknowledged)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private var title: String {
        if plan.items.isEmpty { return plan.blocked.count == 1 ? "This can't be moved to the Trash" : "These can't be moved to the Trash" }
        if plan.items.count == 1 { return "Move \u{201C}\(plan.items[0].node.displayName)\u{201D} to the Trash?" }
        return "Move \(plan.items.count) items to the Trash?"
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("\(formatBytes(plan.onDisk)) on disk")
                if plan.fileCount > 1 { Text("· \(plan.fileCount.formatted()) files").foregroundStyle(.secondary) }
            }
            .fontWeight(.medium)
            if plan.reclaimable < plan.onDisk {
                Text("Emptying the Trash would free about \(formatBytes(plan.reclaimable)). The other \(formatBytes(plan.onDisk - plan.reclaimable)) is shared with APFS clones or hard links elsewhere, so it stays in use.")
                    .foregroundStyle(.orange)
            } else {
                Text("Emptying the Trash would free about \(formatBytes(plan.reclaimable)).")
            }
            Text("Items go to the Trash. Nothing is deleted, and no space is freed, until you empty it.")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct ItemRow: View {
    let node: FileNode
    let warnings: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: node.category.symbol).foregroundStyle(node.category.color).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.displayName).fontWeight(.medium).lineLimit(1)
                    Text(node.friendlyPath).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(formatBytes(node.allocatedSize)).monospacedDigit()
                    if node.reclaimableSize < node.allocatedSize {
                        Text("frees \(formatBytes(node.reclaimableSize))").font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            if let match = KnowledgeBase.shared.lookup(node), match.entry.safety == .safe {
                Label("\(match.isInside ? "Inside " : "")\(match.entry.name): \(match.entry.safety.label.lowercased())",
                      systemImage: match.entry.safety.symbol)
                    .font(.callout)
                    .foregroundStyle(match.entry.safety.color)
                    .padding(.leading, 26)
            }
            ForEach(warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.leading, 26)
            }
        }
    }
}
