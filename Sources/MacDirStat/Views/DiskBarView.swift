import SwiftUI

/// The whole startup disk as one bar: the current scan, the rest of the Data volume, macOS, the
/// support volumes, and free space. The slices always add up to the disk's capacity.
struct DiskBarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let summary = model.diskSummary {
            DiskBar(summary: summary, segments: model.diskSegments())
        }
    }
}

/// The bar itself, independent of app state (also rendered by `--render-disk`).
struct DiskBar: View {
    let summary: DiskSummary
    let segments: [DiskSegment]

    var body: some View {
        let capacity = max(summary.container.capacity, 1)
        VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "internaldrive").foregroundStyle(.secondary)
                    Text("Macintosh HD").fontWeight(.semibold)
                    Text("\(formatBytes(summary.container.capacity)) · \(formatBytes(summary.container.free)) free")
                        .foregroundStyle(.secondary)
                    if let purgeable = summary.purgeable, purgeable > 0 {
                        Text("(+\(formatBytes(purgeable)) purgeable)")
                            .foregroundStyle(.secondary)
                            .help("Used space macOS can free on its own when it needs room (caches, iCloud downloads).")
                    }
                    Spacer()
                }
                .font(.callout)

                GeometryReader { geometry in
                    HStack(spacing: 1) {
                        ForEach(segments) { segment in
                            let fraction = Double(segment.bytes) / Double(capacity)
                            Self.fill(for: segment.kind)
                                .frame(width: max(segment.bytes > 0 ? 2 : 0,
                                                  (geometry.size.width - CGFloat(segments.count)) * fraction))
                                .help("\(segment.label): \(formatBytes(segment.bytes))\n\(segment.detail)")
                        }
                    }
                }
                .frame(height: 14)
                .clipShape(RoundedRectangle(cornerRadius: 4))

                HStack(spacing: 14) {
                    ForEach(segments) { segment in
                        HStack(spacing: 4) {
                            Self.fill(for: segment.kind).frame(width: 10, height: 10).clipShape(RoundedRectangle(cornerRadius: 2))
                            Text(segment.label)
                            Text(formatBytes(segment.bytes)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .help(segment.detail)
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
    }

    static func fill(for kind: DiskSegment.Kind) -> some View {
        Group {
            switch kind {
            case .scanned: Color.accentColor
            case .restOfData: Color.accentColor.opacity(0.35)
            case .system: Color(white: 0.45)
            case .support: Color(white: 0.62)
            case .overhead: Color(white: 0.25)
            case .free: Color.secondary.opacity(0.18)
            }
        }
    }
}

/// Shown when the app can't read protected folders.
struct FullDiskAccessBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.hasFullDiskAccess, !model.fullDiskAccessBannerDismissed {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield").font(.title2).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Full Disk Access is off").fontWeight(.semibold)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 6) {
                    HStack {
                        Button("Not Now") { model.fullDiskAccessBannerDismissed = true }
                        Button("Open Settings") { model.openFullDiskAccessSettings() }
                            .buttonStyle(.borderedProminent)
                    }
                    HStack {
                        Button("Check Again") { model.recheckFullDiskAccess() }
                        if Bundle.main.bundleURL.pathExtension == "app" {
                            Button("Relaunch") { model.relaunch() }
                                .help("macOS often applies the permission only after the app restarts.")
                        }
                    }
                    .controlSize(.small)
                }
            }
            .padding(12)
            .background(Color.orange.opacity(0.10))
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    private var message: String {
        var text = "macOS blocks some folders (Mail, Messages, other apps' data) unless MacDirStat has Full Disk Access, "
            + "so their space shows up as \"not seen\". In System Settings › Privacy & Security › Full Disk Access, "
            + "turn on MacDirStat (use + to add it from the build folder if it isn't listed), then relaunch."
        if let count = model.stats?.unreadablePaths.count, count > 0 {
            text += " This scan couldn't read \(count.formatted()) folders."
        }
        return text
    }
}
