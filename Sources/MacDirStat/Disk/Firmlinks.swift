import AppKit
import Foundation

/// macOS splits the startup disk into a sealed System volume (mounted at /) and a writable Data volume
/// (mounted at /System/Volumes/Data). "Firmlinks" make Data folders appear at their usual places:
/// /Users is really /System/Volumes/Data/Users. A whole-disk scan walks the Data volume directly, so
/// nothing is counted twice; this maps its paths back to the familiar ones for display.
struct Firmlinks {
    static let dataRoot = DiskLayout.dataVolumePath
    static let shared = Firmlinks(contents: (try? String(contentsOfFile: "/usr/share/firmlinks", encoding: .utf8)) ?? "")

    /// (path on the Data volume relative to its root, path users see), longest first.
    private let links: [(dataRelative: String, visible: String)]

    /// `contents` uses the /usr/share/firmlinks format: "<visible path>\t<data-relative path>" per line.
    init(contents: String) {
        links = contents.split(separator: "\n").compactMap { line -> (String, String)? in
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0].hasPrefix("/") else { return nil }
            return (parts[1], parts[0])
        }
        .sorted { $0.0.count > $1.0.count }
    }

    /// "/System/Volumes/Data/Users/me/x" → "/Users/me/x". Other paths are returned unchanged.
    func displayPath(_ path: String) -> String {
        guard path.hasPrefix(Self.dataRoot + "/") else { return path }
        let relative = String(path.dropFirst(Self.dataRoot.count + 1))
        for link in links where relative == link.dataRelative || relative.hasPrefix(link.dataRelative + "/") {
            return link.visible + relative.dropFirst(link.dataRelative.count)
        }
        return path
    }

    static func isDataVolumeRoot(_ path: String) -> Bool {
        (path as NSString).standardizingPath == dataRoot
    }
}

/// Whether this app has Full Disk Access. macOS has no API for asking; the standard check is trying to
/// open a file only Full Disk Access unlocks (the privacy database itself).
enum FullDiskAccess {
    static func isGranted() -> Bool {
        let probes = [
            NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db",
            "/Library/Application Support/com.apple.TCC/TCC.db",
            NSHomeDirectory() + "/Library/Safari",
        ]
        for path in probes {
            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return true
            }
            if errno == EPERM || errno == EACCES { return false }
            // ENOENT etc.: inconclusive, try the next probe.
        }
        return false
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
