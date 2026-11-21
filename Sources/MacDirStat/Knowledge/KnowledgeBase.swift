import Foundation

/// "What is this, and is it safe to delete?" for well-known space users.
///
/// Patterns are paths as users know them. `~` is the home folder, `*` matches one path component (and
/// works as a glob inside one, like `*.photoslibrary`), and `**` matches any number of components.
/// When several entries match, the most specific one wins (more literal components, then longer).
struct KnowledgeEntry: Identifiable, Equatable {
    enum Safety: String, CaseIterable {
        /// Rebuilt or re-downloaded automatically when needed.
        case safe
        /// Can go, but getting it back takes time, bandwidth, or a manual step.
        case costly
        /// Don't delete here: it's your data, or the owning app must manage it.
        case keep

        var label: String {
            switch self {
            case .safe: "Safe to delete"
            case .costly: "Safe, but slow to get back"
            case .keep: "Don't delete here"
            }
        }

        var symbol: String {
            switch self {
            case .safe: "checkmark.circle.fill"
            case .costly: "arrow.clockwise.circle.fill"
            case .keep: "hand.raised.fill"
            }
        }
    }

    let pattern: String
    let name: String
    let safety: Safety
    let explanation: String
    /// The proper way to clean it up, if there's a better one than the Trash.
    let howToClear: String?
    /// A Terminal command that does it, if there is one.
    let command: String?

    var id: String { pattern }

    init(_ pattern: String, _ name: String, _ safety: Safety, _ explanation: String,
         howToClear: String? = nil, command: String? = nil) {
        self.pattern = pattern
        self.name = name
        self.safety = safety
        self.explanation = explanation
        self.howToClear = howToClear
        self.command = command
    }
}

struct KnowledgeBase {
    struct Match {
        let entry: KnowledgeEntry
        /// The node the entry describes: the item itself, or the folder it's inside.
        let node: FileNode
        var isInside: Bool
    }

    let entries: [KnowledgeEntry]
    private let compiled: [(entry: KnowledgeEntry, components: [String], specificity: Int)]

    static let shared = KnowledgeBase(entries: KnowledgeBase.builtIn)

    init(entries: [KnowledgeEntry], home: String = NSHomeDirectory()) {
        self.entries = entries
        compiled = entries.map { entry in
            let expanded = entry.pattern.hasPrefix("~") ? home + entry.pattern.dropFirst() : entry.pattern
            let components = expanded.split(separator: "/").map(String.init)
            // Exact names count most, globs ("*.app") less, wildcards not at all.
            let specificity = components.reduce(0) { score, part in
                if part == "*" || part == "**" { return score }
                return score + (part.contains(where: { "*?[".contains($0) }) ? 1 : 2)
            }
            return (entry, components, specificity)
        }
    }

    /// The most specific entry for exactly this path (familiar form).
    func entry(forPath path: String) -> KnowledgeEntry? {
        let components = path.split(separator: "/").map(String.init)
        return compiled
            .filter { Self.matches(pattern: $0.components[...], path: components[...]) }
            .max { a, b in
                a.specificity != b.specificity ? a.specificity < b.specificity : a.components.count < b.components.count
            }?
            .entry
    }

    /// The entry for `node`, or for the nearest folder it's inside.
    func lookup(_ node: FileNode) -> Match? {
        var current: FileNode? = node
        while let candidate = current {
            if let entry = entry(forPath: candidate.friendlyPath) {
                return Match(entry: entry, node: candidate, isInside: candidate !== node)
            }
            current = candidate.parent
        }
        return nil
    }

    /// Glob-style match of path components: `*` = one component (or a glob within it), `**` = any number.
    static func matches(pattern: ArraySlice<String>, path: ArraySlice<String>) -> Bool {
        guard let first = pattern.first else { return path.isEmpty }
        if first == "**" {
            let rest = pattern.dropFirst()
            var remaining = path
            while true {
                if matches(pattern: rest, path: remaining) { return true }
                guard !remaining.isEmpty else { return false }
                remaining = remaining.dropFirst()
            }
        }
        guard let component = path.first, fnmatch(first, component, 0) == 0 else { return false }
        return matches(pattern: pattern.dropFirst(), path: path.dropFirst())
    }
}

extension KnowledgeBase {
    static let builtIn: [KnowledgeEntry] = [
        // MARK: Xcode & simulators
        KnowledgeEntry("~/Library/Developer/Xcode/DerivedData", "Xcode build data", .safe,
                       "Intermediate build products and indexes for every project you've built in Xcode. Xcode rebuilds what it needs next time you build.",
                       howToClear: "Quit Xcode first, then delete it (or one project's folder inside).",
                       command: "rm -rf ~/Library/Developer/Xcode/DerivedData"),
        KnowledgeEntry("~/Library/Developer/Xcode/DerivedData/*", "One project's Xcode build data", .safe,
                       "Build products and index for a single Xcode project. Rebuilt the next time you build it."),
        KnowledgeEntry("~/Library/Developer/Xcode/DerivedData/ModuleCache.noindex", "Xcode module cache", .safe,
                       "Precompiled system and package modules shared by all your projects. Rebuilt on the next build."),
        KnowledgeEntry("~/Library/Developer/Xcode/Archives", "Xcode archives", .costly,
                       "Builds you archived for distribution. Old ones are only needed to read crash reports from that version or to re-export it.",
                       howToClear: "Delete old ones in Xcode › Window › Organizer › Archives."),
        KnowledgeEntry("~/Library/Developer/Xcode/iOS DeviceSupport", "iPhone/iPad debug symbols", .safe,
                       "Debug symbols Xcode copies from each iOS version you've connected a device with. Copied again (slowly) the next time you debug on that version.",
                       howToClear: "Delete versions you no longer test on, or the whole folder."),
        KnowledgeEntry("~/Library/Developer/Xcode/*DeviceSupport", "Device debug symbols", .safe,
                       "Debug symbols Xcode copies from connected devices (watchOS, tvOS, visionOS…). Copied again when you next debug on that version."),
        KnowledgeEntry("~/Library/Developer/Xcode/UserData/Previews", "SwiftUI preview data", .safe,
                       "Simulator data for Xcode's SwiftUI previews. Recreated when previews next run."),
        KnowledgeEntry("~/Library/Developer/CoreSimulator/Devices", "iOS Simulator devices", .costly,
                       "Each simulator device and everything installed on it. Removing a device loses its apps and data; Xcode can recreate fresh ones.",
                       howToClear: "Remove devices for runtimes you no longer have, rather than deleting folders by hand.",
                       command: "xcrun simctl delete unavailable"),
        KnowledgeEntry("~/Library/Developer/CoreSimulator/Caches", "Simulator caches", .safe,
                       "Caches for the iOS Simulator. Rebuilt automatically."),
        KnowledgeEntry("/Library/Developer/CoreSimulator/**", "Simulator runtimes", .costly,
                       "Downloaded iOS, watchOS and visionOS simulator runtimes (several GB each). Re-downloadable from Xcode.",
                       howToClear: "Remove them in Xcode › Settings › Components (or Platforms), not in Finder.",
                       command: "xcrun simctl runtime list"),
        KnowledgeEntry("~/Library/Caches/com.apple.dt.Xcode", "Xcode cache", .safe, "Xcode's own cache. Rebuilt automatically."),

        // MARK: General caches
        KnowledgeEntry("~/Library/Caches", "App caches", .safe,
                       "Temporary files apps keep to work faster. Apps recreate what they need, though some will be slower or sign you in again the first time.",
                       howToClear: "Quit apps first. Deleting the contents (not the folder) is safest."),
        KnowledgeEntry("~/Library/Caches/*", "An app's cache", .safe,
                       "Cached data for one app. It's recreated when needed; quit the app first."),
        KnowledgeEntry("~/.Trash", "Trash", .safe,
                       "Things you've moved to the Trash. They still take space until you empty it.",
                       howToClear: "Empty the Trash in Finder."),

        // MARK: Package managers
        KnowledgeEntry("~/Library/Caches/Homebrew", "Homebrew download cache", .safe,
                       "Downloaded packages Homebrew keeps after installing. Not needed once installed.",
                       command: "brew cleanup --prune=all"),
        KnowledgeEntry("/opt/homebrew", "Homebrew", .keep,
                       "Homebrew and everything installed with it (command-line tools, libraries).",
                       howToClear: "Remove what you don't use with `brew uninstall`, then `brew autoremove`.",
                       command: "brew autoremove"),
        KnowledgeEntry("~/.npm", "npm cache", .safe, "Packages npm downloaded. Re-downloaded when needed.",
                       command: "npm cache clean --force"),
        KnowledgeEntry("~/Library/Caches/pip", "pip cache", .safe, "Python packages pip downloaded. Re-downloaded when needed.",
                       command: "pip cache purge"),
        KnowledgeEntry("~/.cache/pip", "pip cache", .safe, "Python packages pip downloaded. Re-downloaded when needed.",
                       command: "pip cache purge"),
        KnowledgeEntry("~/.cache/uv", "uv cache", .safe, "Python packages uv downloaded or built. Re-downloaded when needed.",
                       command: "uv cache clean"),
        KnowledgeEntry("~/Library/Caches/uv", "uv cache", .safe, "Python packages uv downloaded or built. Re-downloaded when needed.",
                       command: "uv cache clean"),
        KnowledgeEntry("~/Library/Caches/pnpm", "pnpm cache", .safe, "Packages pnpm downloaded.", command: "pnpm store prune"),
        KnowledgeEntry("~/Library/pnpm", "pnpm store", .costly, "pnpm's shared package store, linked into your projects.",
                       command: "pnpm store prune"),
        KnowledgeEntry("~/.cargo/registry", "Rust crate cache", .safe, "Crates Cargo downloaded. Re-downloaded when needed."),
        KnowledgeEntry("~/.rustup/toolchains", "Rust toolchains", .costly, "Installed Rust compiler versions.",
                       command: "rustup toolchain list"),
        KnowledgeEntry("~/.gradle/caches", "Gradle cache", .safe, "Dependencies and build caches for Gradle (Android, Java). Rebuilt when needed."),
        KnowledgeEntry("**/node_modules", "Node.js dependencies", .safe,
                       "A project's installed JavaScript packages. Reinstalled with `npm install` (or pnpm/yarn) from the project's lockfile."),
        KnowledgeEntry("**/.venv", "Python virtual environment", .safe,
                       "A project's installed Python packages. Recreated from its requirements or lockfile (e.g. `uv sync`)."),
        KnowledgeEntry("**/venv", "Python virtual environment", .safe,
                       "A project's installed Python packages. Recreated from its requirements file."),
        KnowledgeEntry("**/__pycache__", "Python bytecode cache", .safe, "Compiled Python files. Recreated automatically."),
        KnowledgeEntry("**/.git", "Git history", .keep,
                       "The project's entire version history. Deleting it loses every commit not pushed elsewhere.",
                       howToClear: "To shrink it, try `git gc` inside the project.", command: "git gc --aggressive"),

        // MARK: AI models
        KnowledgeEntry("~/.cache/huggingface", "Hugging Face cache", .costly,
                       "Models and datasets downloaded by Hugging Face tools (transformers, diffusers, MLX…). Re-downloaded on next use, which can be many GB.",
                       howToClear: "Remove the models you don't use rather than the whole cache.",
                       command: "hf cache scan"),
        KnowledgeEntry("~/.cache/huggingface/hub/models--*", "A downloaded Hugging Face model", .costly,
                       "One model's weights. Re-downloaded the next time something loads it."),
        KnowledgeEntry("~/.ollama/models", "Ollama models", .costly,
                       "Models pulled with Ollama. Re-downloadable with `ollama pull`.",
                       howToClear: "Remove models with `ollama rm <name>` so Ollama's index stays consistent.",
                       command: "ollama list"),
        KnowledgeEntry("~/.lmstudio/models", "LM Studio models", .costly,
                       "Models downloaded in LM Studio. Re-downloadable.", howToClear: "Delete them in LM Studio's My Models."),
        KnowledgeEntry("~/.cache/lm-studio/models", "LM Studio models", .costly,
                       "Models downloaded in LM Studio (older location). Re-downloadable.",
                       howToClear: "Delete them in LM Studio's My Models."),

        // MARK: Your data
        KnowledgeEntry("~/Pictures/*.photoslibrary", "Photos library", .keep,
                       "Your photos and videos. Deleting it deletes them (and with iCloud Photos, can remove them everywhere).",
                       howToClear: "To free space, turn on Photos › Settings › iCloud › Optimize Mac Storage, or delete photos inside Photos."),
        KnowledgeEntry("~/Library/Mail", "Mail", .keep, "Your downloaded email and attachments.",
                       howToClear: "Delete or archive mail in Mail; large attachments can be removed from messages there."),
        KnowledgeEntry("~/Library/Messages", "Messages", .keep, "Your message history.",
                       howToClear: "Use System Settings › General › Storage › Messages to review large attachments."),
        KnowledgeEntry("~/Library/Messages/Attachments", "Messages attachments", .costly,
                       "Photos, videos and files sent in Messages. Deleting files here leaves broken attachments in conversations.",
                       howToClear: "Review them in System Settings › General › Storage › Messages, or delete conversations in Messages."),
        KnowledgeEntry("~/Library/Application Support/MobileSync/Backup", "iPhone & iPad backups", .costly,
                       "Local backups of your devices. Old ones are often obsolete, but the latest may be your only backup.",
                       howToClear: "Manage them in Finder: select your device › Manage Backups."),
        KnowledgeEntry("~/Library/Mobile Documents", "iCloud Drive", .keep,
                       "Files in iCloud Drive. Deleting them here deletes them on all your devices.",
                       howToClear: "To free space on this Mac only, right-click files in Finder › Remove Download."),

        // MARK: Apps & system
        KnowledgeEntry("~/Library/Containers/com.docker.docker", "Docker Desktop", .costly,
                       "Docker's virtual disk with all your images, containers and volumes.",
                       howToClear: "Clean up from Docker, not Finder.", command: "docker system prune"),
        KnowledgeEntry("~/Library/Containers/com.docker.docker/Data/vms/*/data/Docker.raw", "Docker disk image", .costly,
                       "One big file holding every Docker image, container and volume. Deleting it wipes them all.",
                       howToClear: "Reclaim space with `docker system prune`, or shrink the disk limit in Docker Desktop › Settings › Resources.",
                       command: "docker system prune --volumes"),
        KnowledgeEntry("~/Library/Application Support/Steam/steamapps", "Steam games", .costly,
                       "Installed Steam games. Re-downloadable from Steam.", howToClear: "Uninstall games from your Steam library."),
        KnowledgeEntry("/Library/Application Support/com.apple.idleassetsd", "Aerial wallpapers & screen savers", .safe,
                       "Downloaded aerial video wallpapers and screen savers. macOS downloads them again if you pick them.",
                       howToClear: "Remove downloaded aerials in System Settings › Wallpaper."),
        KnowledgeEntry("/private/var/vm", "Swap & sleep image", .keep,
                       "Memory macOS swapped to disk, and the sleep image. Managed by macOS; it shrinks after a restart."),
        KnowledgeEntry("/System/Library/AssetsV2", "macOS downloadable assets", .keep,
                       "Components macOS downloads on demand (Siri voices, dictation, documentation…). Managed by macOS."),
        KnowledgeEntry("/Applications/*.app", "An app", .costly,
                       "An application. Reinstallable from the App Store or its website.",
                       howToClear: "If it came with an uninstaller, use that. Otherwise move it to the Trash; its settings stay in ~/Library until removed."),
    ]
}
