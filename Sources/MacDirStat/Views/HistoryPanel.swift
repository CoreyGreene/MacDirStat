import SwiftUI

/// Past scans of the current folder, with how much it changed between them.
struct HistoryPanel: View {
    @Environment(AppModel.self) private var model
    @AppStorage("historyExpanded") private var expanded = true

    var body: some View {
        @Bindable var model = model
        let history = model.history

        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                if history.count > 1, model.comparison == nil {
                    Button {
                        model.compare(with: history[1])
                    } label: {
                        Label("What changed since the last scan?", systemImage: "arrow.left.arrow.right")
                    }
                    .controlSize(.small)
                    .disabled(model.isComparing)
                }
                if history.count <= 1 {
                    Text(model.saveScans
                         ? "Each scan of this folder is saved. Scan it again later to see how it changed."
                         : "Saving is off, so there's nothing to compare yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !history.isEmpty {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(history.enumerated()), id: \.element.id) { index, snapshot in
                                let older = index + 1 < history.count ? history[index + 1] : nil
                                SnapshotRow(snapshot: snapshot, change: older.map { snapshot.onDisk - $0.onDisk },
                                            isCurrent: index == 0,
                                            isBaseline: model.comparison?.baseline.id == snapshot.id,
                                            compare: index == 0 ? nil : { model.compare(with: snapshot) })
                                    .contextMenu {
                                        if index > 0 {
                                            Button("Compare with Current Scan") { model.compare(with: snapshot) }
                                        }
                                        if let older {
                                            Button("Compare with the Scan Before It") { model.compare(with: older, newer: snapshot) }
                                        }
                                        Divider()
                                        Button("Delete This Snapshot", role: .destructive) { model.deleteSnapshot(snapshot) }
                                    }
                            }
                        }
                    }
                    .frame(maxHeight: 150)
                }
                Toggle("Save each scan", isOn: $model.saveScans)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
                    .help("Snapshots stay on this Mac, in ~/Library/Application Support/MacDirStat. Only folders of 1 MB or more and files of 50 MB or more are kept.")
            }
            .padding(.top, 4)
        } label: {
            HStack {
                Label("History", systemImage: "clock.arrow.circlepath").font(.callout.weight(.medium))
                Spacer()
                if history.count > 1 {
                    Text("\(history.count) scans").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct SnapshotRow: View {
    let snapshot: ScanSnapshot
    let change: Int64?
    let isCurrent: Bool
    var isBaseline = false
    var compare: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Text(snapshot.date.formatted(.relative(presentation: .named)))
                .help(snapshot.date.formatted(date: .complete, time: .standard))
            if isCurrent { Text("this scan").font(.caption2).foregroundStyle(.secondary) }
            if isBaseline { Text("comparing").font(.caption2.weight(.semibold)).foregroundStyle(Color.accentColor) }
            if let compare, !isBaseline {
                Button(action: compare) { Image(systemName: "arrow.left.arrow.right") }
                    .buttonStyle(.borderless)
                    .help("Compare this scan with the current one")
            }
            Spacer()
            if let change {
                Text(Self.describe(change))
                    .foregroundStyle(change > 0 ? Color.red : change < 0 ? Color.green : Color.secondary)
                    .monospacedDigit()
            }
            Text(formatBytes(snapshot.onDisk)).monospacedDigit().frame(width: 72, alignment: .trailing)
        }
        .font(.caption)
        .padding(.vertical, 2)
        .help("\(snapshot.files.formatted()) files · \(formatBytes(snapshot.reclaimable)) reclaimable · scanned in \(String(format: "%.1f", snapshot.duration)) s")
    }

    static func describe(_ change: Int64) -> String {
        if change == 0 { return "no change" }
        return (change > 0 ? "+" : "−") + formatBytes(abs(change))
    }
}
