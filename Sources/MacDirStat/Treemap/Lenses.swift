import CoreServices
import SwiftUI

/// Time buckets and colors for the Age and Last Used lenses.
///
/// One hue (blue), ordinal steps 600 → 100: recent work sinks toward the dark background and old,
/// forgotten things are the lightest, so they stand out. Each step clears 2:1 against the treemap
/// background (2.15:1 to 13.15:1) and neighbors are ~10 OKLab ΔE apart; the legend and hover text name
/// every bucket, so color is never the only cue.
enum AgeBuckets {
    static let day: Int64 = 86_400
    /// Upper age limit of each bucket (the last bucket has none).
    static let limits: [Int64] = [7 * day, 30 * day, 182 * day, 365 * day, 3 * 365 * day]
    static let labels = ["Past week", "Past month", "Past 6 months", "Past year", "Past 3 years", "Over 3 years"]
    static let colors: [Color] = ["184f95", "256abf", "3987e5", "6da7ec", "9ec5f4", "cde2fb"].map(Color.init(hex:))
    static let unknown = Color(white: 0.42)

    /// 0…5 for a timestamp, or nil if unknown.
    static func bucket(for timestamp: Int64, now: Int64) -> Int? {
        guard timestamp > 0 else { return nil }
        let age = max(0, now - timestamp)
        return limits.firstIndex { age < $0 } ?? limits.count
    }

    static func color(for timestamp: Int64, now: Int64) -> Color {
        bucket(for: timestamp, now: now).map { colors[$0] } ?? unknown
    }

    static func describe(_ timestamp: Int64, now: Int64 = Int64(Date().timeIntervalSince1970)) -> String {
        guard timestamp > 0 else { return "unknown" }
        return Date(timeIntervalSince1970: TimeInterval(timestamp))
            .formatted(.relative(presentation: .named, unitsStyle: .wide))
    }
}

extension Color {
    init(hex: String) {
        let value = UInt32(hex, radix: 16) ?? 0
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}

/// "Big and untouched": items of at least `minimumBytes` that nothing has read or written in `months`.
///
/// Apps and other packages (photo libraries, Final Cut bundles, frameworks…) are judged as a whole and
/// never broken into pieces. For an app, "used" means *opened*, from Spotlight: macOS reads files inside
/// apps all the time, so their access times say nothing. An app that was never opened counts from its newest
/// *file* (its last real update): the bundle folder's own date changes for trivial reasons, like the App Store
/// refreshing a receipt.
struct UntouchedFilter: Equatable {
    var minimumBytes: Int64 = 500_000_000
    var months = 6

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.minimumBytes == rhs.minimumBytes && lhs.months == rhs.months
    }

    /// When the app at `path` was last opened, per Spotlight (nil if never). Replaceable in tests.
    var lastOpened: (String) -> Int64? = Spotlight.lastOpened
    /// Items MacDirStat wouldn't move to the Trash (system areas…) are never suggested.
    var policy = DeletionPolicy()

    static let packageExtensions: Set<String> = [
        "app", "photoslibrary", "photolibrary", "musiclibrary", "tvlibrary", "fcpbundle", "imovielibrary",
        "xcarchive", "framework", "bundle", "plugin", "appex", "kext", "rtfd", "band", "logicx", "sparsebundle",
    ]

    static func isPackage(_ node: FileNode) -> Bool {
        node.isDirectory && packageExtensions.contains((node.name as NSString).pathExtension.lowercased())
    }

    static func isApp(_ node: FileNode) -> Bool {
        node.isDirectory && (node.name as NSString).pathExtension.lowercased() == "app"
    }

    /// When `node` was last used, by the rules above.
    func lastUsed(_ node: FileNode) -> Int64 {
        guard Self.isApp(node) else { return node.lastUsed }
        return lastOpened(node.friendlyPath) ?? Self.newestFileModified(in: node)
    }

    /// "used 3 months ago", or for apps "opened …" / "never opened (last updated …)".
    func describeUse(_ node: FileNode) -> String {
        guard Self.isApp(node) else { return "used \(AgeBuckets.describe(node.lastUsed))" }
        if let opened = lastOpened(node.friendlyPath) { return "opened \(AgeBuckets.describe(opened))" }
        return "never opened (last updated \(AgeBuckets.describe(Self.newestFileModified(in: node))))"
    }

    /// The newest modified time of any regular file inside `node`. Folders' and symlinks' own dates are
    /// ignored: they change when a bundle is copied or moved into place, not when it's updated.
    static func newestFileModified(in node: FileNode) -> Int64 {
        var newest: Int64 = 0
        var stack = [node]
        while let current = stack.popLast() {
            switch current.kind {
            case .directory: stack.append(contentsOf: current.children)
            case .file: newest = max(newest, current.modified)
            case .symlink: break
            }
        }
        return newest
    }

    static let sizeChoices: [Int64] = [100_000_000, 500_000_000, 1_000_000_000, 5_000_000_000]
    static let monthChoices = [3, 6, 12, 24]

    func cutoff(now: Int64) -> Int64 { now - Int64(months) * 30 * AgeBuckets.day }

    /// The top-most matches under `root`, biggest first. A folder matches when nothing inside it was used
    /// since the cutoff; then its contents aren't listed separately.
    func matches(in root: FileNode, measure: SizeMeasure, now: Int64 = Int64(Date().timeIntervalSince1970)) -> [FileNode] {
        let cutoff = cutoff(now: now)
        var found: [FileNode] = []
        var stack = root.children
        while let node = stack.popLast() {
            guard node.size(measure) >= minimumBytes else { continue } // nothing inside can be big enough either
            let used = lastUsed(node)
            if used > 0, used < cutoff, !policy.evaluate(node, scanRoot: root).isBlocked {
                found.append(node)
            } else if node.isDirectory, !Self.isPackage(node) {
                // Protected folders (~/Library…) can still hold things that may go, so look inside.
                stack.append(contentsOf: node.children)
            }
        }
        return found.sorted { $0.size(measure) > $1.size(measure) }
    }
}

enum Spotlight {
    /// Finder's "Last opened" date for a file or app, or nil if Spotlight has none.
    static func lastOpened(_ path: String) -> Int64? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString),
              let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date else { return nil }
        return Int64(date.timeIntervalSince1970)
    }
}

/// How the treemap colors and dims its tiles.
struct TileStyle {
    var mode: ColorMode = .type
    var comparison: Comparison?
    var now: Int64 = Int64(Date().timeIntervalSince1970)
    /// When set, tiles outside these nodes are dimmed (the Big & untouched view).
    var highlight: Set<ObjectIdentifier>?

    /// The fill for a non-folder tile, or nil for the normal Type colors.
    func color(for tile: TreemapTile) -> Color? {
        let node = tile.node
        switch mode {
        case .type:
            return nil
        case .growth:
            guard let comparison else { return nil }
            let found = comparison.changeAndSource(for: node)
            return GrowthPalette.color(for: found?.change, own: found?.own ?? true)
        case .age:
            if case .smallItems = tile.kind { return AgeBuckets.unknown }
            return AgeBuckets.color(for: node.isDirectory ? node.newestModified : node.modified, now: now)
        case .lastUsed:
            if case .smallItems = tile.kind { return AgeBuckets.unknown }
            return AgeBuckets.color(for: node.lastUsed, now: now)
        }
    }

    func isDimmed(_ tile: TreemapTile) -> Bool {
        guard let highlight else { return false }
        var current: FileNode? = tile.node
        while let node = current {
            if highlight.contains(node.id) { return false }
            current = node.parent
        }
        return true
    }
}
