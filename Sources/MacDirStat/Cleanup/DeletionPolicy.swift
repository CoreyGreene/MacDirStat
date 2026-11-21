import Foundation

/// Decides what may be moved to the Trash, and what needs a second look first.
///
/// Rules are checked against the path users know (`/Users/…`, not `/System/Volumes/Data/Users/…`).
struct DeletionPolicy {
    struct Verdict: Equatable {
        /// Why this can't be moved to the Trash at all, or nil if it can.
        var blockedReason: String?
        /// Things to read before confirming.
        var warnings: [String] = []

        var isBlocked: Bool { blockedReason != nil }
    }

    var home: String = NSHomeDirectory()
    var now: Date = Date()
    var isReadOnlyVolume: (String) -> Bool = ReadOnlyVolume.contains
    /// The guide: "don't delete here" and "slow to get back" items get a warning.
    var knowledge: KnowledgeBase? = .shared

    /// Folders that must stay even though what's inside them may go.
    private var protectedFolders: Set<String> {
        let homeFolders = ["", "/Library", "/Desktop", "/Documents", "/Downloads", "/Pictures", "/Movies",
                           "/Music", "/Public", "/Applications", "/.Trash", "/Library/Mobile Documents"]
        return Set(homeFolders.map { home + $0 } + [
            "/", DiskLayout.dataVolumePath, "/Users", "/Users/Shared", "/Applications", "/Library", "/Volumes",
            "/private", "/opt", "/usr/local", "/cores",
        ])
    }

    /// System areas: macOS manages these, and most are protected by System Integrity Protection anyway.
    private static let systemPrefixes = ["/System/", "/bin/", "/sbin/", "/usr/", "/private/", "/Library/Apple/",
                                         "/System/Volumes/"]
    private static let systemExceptions = ["/usr/local/"]

    func evaluate(_ node: FileNode, scanRoot: FileNode? = nil) -> Verdict {
        let path = (node.friendlyPath as NSString).standardizingPath
        var verdict = Verdict()

        if let scanRoot, node === scanRoot {
            verdict.blockedReason = "This is the folder you scanned. Scan its parent folder to remove it."
            return verdict
        }
        if protectedFolders.contains(path) {
            verdict.blockedReason = "\(node.displayName) is a standard folder macOS expects to exist. You can remove what's inside it instead."
            return verdict
        }
        if path.hasPrefix(home + "/.Trash/") {
            verdict.blockedReason = "Already in the Trash."
            return verdict
        }
        let withSlash = path + "/"
        if Self.systemPrefixes.contains(where: { withSlash.hasPrefix($0) }),
           !Self.systemExceptions.contains(where: { withSlash.hasPrefix($0) }) {
            verdict.blockedReason = "Part of macOS. The system manages this area and cleans it up itself."
            return verdict
        }
        if isReadOnlyVolume(node.path) {
            verdict.blockedReason = "On a read-only volume, so it can't be changed."
            return verdict
        }

        if path.hasPrefix(home + "/Library/Mobile Documents/") || node.isCloudPlaceholder {
            verdict.warnings.append("In iCloud Drive: moving it to the Trash removes it from all your devices.")
        } else if path.hasPrefix(home + "/Library/") {
            verdict.warnings.append("Inside ~/Library, where apps keep their settings and data. Removing it can reset or break an app.")
        } else if path.hasPrefix("/Library/") {
            verdict.warnings.append("Shared app support files for all users. Removing them can break apps, and may ask for an admin password.")
        }
        if (node.name as NSString).pathExtension.lowercased() == "app" {
            verdict.warnings.append("This is an app. If it came with an uninstaller, that's the cleaner way to remove it.")
        }
        if node.isDirectory, node.children.contains(where: { $0.name == ".git" }) {
            verdict.warnings.append("A git repository: any uncommitted or unpushed work in it goes too.")
        }
        if node.modified > 0, now.timeIntervalSince1970 - Double(node.modified) < 24 * 3600 {
            verdict.warnings.append("Changed in the last 24 hours, so it may still be in use.")
        }
        if let match = knowledge?.lookup(node), match.entry.safety != .safe {
            let entry = match.entry
            let what = match.isInside ? "Inside \(entry.name)" : entry.name
            var text = "\(what): \(entry.safety.label.lowercased()). \(entry.explanation)"
            if let how = entry.howToClear { text += " " + how }
            verdict.warnings.append(text)
        }
        return verdict
    }
}
