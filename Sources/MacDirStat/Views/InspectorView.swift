import AppKit
import SwiftUI

extension KnowledgeEntry.Safety {
    /// Status colors (good / warning / critical), always shown with an icon and a label.
    var color: Color {
        switch self {
        case .safe: Color(hex: "0ca30c")
        case .costly: Color(hex: "fab219")
        case .keep: Color(hex: "d03b3b")
        }
    }
}

/// Details for the selected item: sizes, dates, and what MacDirStat's guide knows about it.
struct InspectorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = model.treeVersion
        if let node = model.selection {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(node)
                    if let match = KnowledgeBase.shared.lookup(node) {
                        KnowledgeCard(match: match)
                    } else {
                        Text("Not in MacDirStat's guide.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let sharing = SharingSummary.of(node, root: model.scanRoot) {
                        SharingCard(summary: sharing)
                    }
                    sizes(node)
                    dates(node)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
        } else {
            ContentUnavailableView("Nothing selected", systemImage: "info.circle",
                                   description: Text("Select a file or folder to see what it is and whether it's safe to delete."))
                .frame(maxHeight: .infinity)
        }
    }

    private func header(_ node: FileNode) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: node.category.symbol).foregroundStyle(node.category.color).font(.title2)
                Text(node.displayName).font(.headline).lineLimit(2)
            }
            Text(node.friendlyPath)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(4)
            HStack {
                Button("Reveal in Finder") { model.revealInFinder(node) }
                if !node.isDirectory { Button("Quick Look") { model.toggleQuickLook() } }
            }
            .controlSize(.small)
        }
    }

    private func sizes(_ node: FileNode) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            row("On disk", formatBytes(node.allocatedSize))
            row("Reclaimable", formatBytes(node.reclaimableSize))
            row("File size", formatBytes(node.logicalSize))
            if node.isDirectory { row("Files", node.fileCount.formatted()) }
        }
        .font(.callout)
    }

    private func dates(_ node: FileNode) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            row(node.isDirectory ? "Newest change" : "Modified",
                AgeBuckets.describe(node.isDirectory ? node.newestModified : node.modified))
            if UntouchedFilter.isApp(node) {
                row("Opened", Spotlight.lastOpened(node.friendlyPath).map { AgeBuckets.describe($0) } ?? "never")
            } else {
                row("Last used", AgeBuckets.describe(node.lastUsed))
            }
        }
        .font(.callout)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }
}

/// What the guide says about an item: safety, what it is, and how to clean it up properly.
struct KnowledgeCard: View {
    let match: KnowledgeBase.Match
    @State private var copied = false

    var body: some View {
        let entry = match.entry
        VStack(alignment: .leading, spacing: 8) {
            Label(entry.safety.label, systemImage: entry.safety.symbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(entry.safety.color)
            Text(match.isInside ? "Inside: \(entry.name)" : entry.name)
                .font(.callout.weight(.semibold))
            if match.isInside {
                Text(match.node.friendlyPath).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
            }
            Text(entry.explanation).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let how = entry.howToClear {
                Text(how).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let command = entry.command {
                HStack(spacing: 6) {
                    Text(command)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        copied = true
                    }
                    .controlSize(.small)
                }
                Text("Runs in Terminal. MacDirStat never runs commands for you.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(entry.safety.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(entry.safety.color.opacity(0.35)))
        .onChange(of: match.entry.id) { copied = false }
    }
}

/// Blocks this item shares with other files: who they are and what deleting frees.
struct SharingCard: View {
    @Environment(AppModel.self) private var model
    let summary: SharingSummary
    private let shownLimit = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.callout.weight(.semibold))
            Text(explanation).font(.callout).fixedSize(horizontal: false, vertical: true)
            if !summary.others.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(summary.kind == .hardLink ? "Other names" : "Other copies")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(summary.others.prefix(shownLimit)) { other in
                        Button { model.reveal(other) } label: {
                            Text(other.friendlyPath)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.link)
                        .help("Select \(other.friendlyPath)")
                    }
                    if summary.others.count > shownLimit {
                        Text("and \(summary.others.count - shownLimit) more")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let note = outsideNote {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if summary.kind != .folder {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow {
                        Text(summary.kind == .hardLink ? "Deleting this name frees" : "Deleting just this frees")
                            .foregroundStyle(.secondary)
                        Text(formatBytes(summary.freedAlone)).monospacedDigit()
                    }
                    if let together = summary.freedTogether {
                        GridRow {
                            Text(summary.kind == .hardLink ? "Deleting all \(summary.copies) names frees"
                                                           : "Deleting all \(summary.copies) copies frees")
                                .foregroundStyle(.secondary)
                            Text(formatBytes(together)).monospacedDigit()
                        }
                    }
                }
                .font(.callout)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var title: String {
        switch summary.kind {
        case .clone: "APFS clone · \(summary.copies) copies"
        case .hardLink: "Hard link · \(summary.copies) names"
        case .untraced: "Partly shared with an edited copy"
        case .folder: "Shared space inside"
        }
    }

    private var symbol: String {
        switch summary.kind {
        case .clone, .untraced: "square.on.square"
        case .hardLink: "link"
        case .folder: "square.stack.3d.up"
        }
    }

    private var explanation: String {
        let shared = formatBytes(summary.sharedBytes)
        switch summary.kind {
        case .clone:
            return "Shares \(shared) of blocks with the other copies. Finder shows every copy at full size, "
                + "but the shared blocks are stored once and only freed when every copy is gone."
        case .hardLink:
            let counted = summary.countedUnder.map { " On Disk counts it once, under \($0.name)." } ?? ""
            return "The same \(shared) file under \(summary.copies) names. Deleting one name frees nothing; "
                + "the space comes back when every name is gone.\(counted)"
        case .untraced:
            return "About \(shared) of this file is shared with a copy it was cloned from or to. It was edited "
                + "since, so macOS no longer says which file that is."
        case .folder:
            return "On Disk counts \(shared) more than Reclaimable here: clones and hard links inside are counted "
                + "once, and blocks shared with copies outside this folder aren't counted."
        }
    }

    private var outsideNote: String? {
        guard summary.outside > 0 else { return nil }
        let what = summary.kind == .hardLink ? (summary.outside == 1 ? "name is" : "names are")
                                             : (summary.outside == 1 ? "copy is" : "copies are")
        return "\(summary.outside) more \(what) outside this scan, so the shared space stays until \(summary.outside == 1 ? "it goes" : "they go") too."
    }
}

/// A small safety marker for list rows: icon only, with the label in its tooltip.
struct KnowledgeBadge: View {
    let entry: KnowledgeEntry

    var body: some View {
        Image(systemName: entry.safety.symbol)
            .foregroundStyle(entry.safety.color)
            .font(.caption)
            .help("\(entry.name): \(entry.safety.label.lowercased())")
            .accessibilityLabel("\(entry.name), \(entry.safety.label)")
    }
}
