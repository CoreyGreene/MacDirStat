import AppKit
import SwiftUI

struct QuickLocation: Identifiable {
    let name: String
    let symbol: String
    let url: URL
    var id: String { url.path }
}

struct OutlineRow: Identifiable {
    let node: FileNode
    let depth: Int
    var id: ObjectIdentifier { node.id }
}

@MainActor
@Observable
final class AppModel {
    // Scan state
    private(set) var scannedURL: URL?
    private(set) var scanRoot: FileNode?
    private(set) var stats: ScanStats?
    private(set) var isScanning = false
    private(set) var progressFiles = 0
    private(set) var progressBytes: Int64 = 0
    private(set) var progressPath = ""
    var errorMessage: String?

    // Navigation state
    private(set) var zoomRoot: FileNode?
    var selection: FileNode?
    private(set) var expanded: Set<ObjectIdentifier> = []
    /// Which size the list and treemap show.
    var measure: SizeMeasure = .onDisk {
        didSet { UserDefaults.standard.set(measure.rawValue, forKey: "sizeMeasure") }
    }
    /// Bumped when the treemap selects something the sidebar should scroll to.
    private(set) var revealToken = 0

    private(set) var recents: [URL] = []

    // Disk-wide state
    private(set) var diskSummary: DiskSummary?
    private(set) var hasFullDiskAccess = FullDiskAccess.isGranted()
    var fullDiskAccessBannerDismissed = false

    /// True when the current scan covers the whole Data volume ("Macintosh HD").
    var isWholeDiskScan: Bool { scannedURL.map { Firmlinks.isDataVolumeRoot($0.path) } ?? false }
    /// True when the current scan is on the startup disk's Data volume (so it fits in the disk bar).
    private(set) var scanIsOnDataVolume = false

    // Cleanup
    /// Set to show the Move to Trash confirmation sheet.
    var pendingCleanup: CleanupPlan?
    /// Bumped whenever the tree changes without a rescan, so views redraw.
    private(set) var treeVersion = 0
    private(set) var isCleaning = false
    private(set) var cleanupMessage: String?
    /// A cleanup removed files that shared blocks with others; reclaimable sizes need a rescan to be exact.
    private(set) var sizesMayBeStale = false
    @ObservationIgnored var trasher: Trasher = SystemTrash()
    @ObservationIgnored private var activeProgress: ScanProgress?
    @ObservationIgnored private let recentsKey = "recentFolders"

    init() {
        recents = (UserDefaults.standard.stringArray(forKey: recentsKey) ?? []).map { URL(fileURLWithPath: $0) }
        refreshDisk()
        measure = UserDefaults.standard.string(forKey: "sizeMeasure").flatMap(SizeMeasure.init(rawValue:)) ?? .onDisk
    }

    let quickLocations: [QuickLocation] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            QuickLocation(name: "Macintosh HD", symbol: "internaldrive", url: URL(fileURLWithPath: DiskLayout.dataVolumePath)),
            QuickLocation(name: "Home", symbol: "house", url: home),
            QuickLocation(name: "Desktop", symbol: "menubar.dock.rectangle", url: home.appending(path: "Desktop")),
            QuickLocation(name: "Documents", symbol: "doc", url: home.appending(path: "Documents")),
            QuickLocation(name: "Downloads", symbol: "arrow.down.circle", url: home.appending(path: "Downloads")),
            QuickLocation(name: "repos", symbol: "chevron.left.forwardslash.chevron.right",
                          url: home.appending(path: "Documents/repos")),
            QuickLocation(name: "Library", symbol: "building.columns", url: home.appending(path: "Library")),
            QuickLocation(name: "Applications", symbol: "square.grid.2x2", url: URL(fileURLWithPath: "/Applications")),
        ]
        return candidates.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }()

    // MARK: Scanning

    func scan(_ url: URL) {
        activeProgress?.cancel()
        let progress = ScanProgress()
        activeProgress = progress

        var isDirectory: ObjCBool = false
        var target = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
            ? url.deletingLastPathComponent() : url
        // "/" is the sealed system volume; the files people mean live on the Data volume.
        if target.path == "/" { target = URL(fileURLWithPath: DiskLayout.dataVolumePath) }

        scannedURL = target
        scanRoot = nil
        zoomRoot = nil
        selection = nil
        expanded = []
        stats = nil
        errorMessage = nil
        cleanupMessage = nil
        sizesMayBeStale = false
        isScanning = true
        progressFiles = 0
        progressBytes = 0
        progressPath = target.path
        addRecent(target)

        let path = target.path(percentEncoded: false)
        Task {
            let poller = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(120))
                    let snapshot = progress.snapshot()
                    progressFiles = snapshot.files
                    progressBytes = snapshot.bytes
                    progressPath = snapshot.path
                }
            }
            defer { poller.cancel() }
            do {
                let (root, stats) = try await DirectoryScanner.scanInBackground(path: path, progress: progress)
                guard progress === activeProgress else { return }
                self.scanRoot = root
                self.zoomRoot = root
                self.stats = stats
                self.scanIsOnDataVolume = DiskLayout.device(for: path) == DiskLayout.device(for: DiskLayout.dataVolumePath)
                self.refreshDisk()
                self.hasFullDiskAccess = FullDiskAccess.isGranted()
            } catch ScanError.cancelled {
                // Superseded or cancelled by the user.
            } catch {
                if progress === activeProgress { errorMessage = error.localizedDescription }
            }
            if progress === activeProgress { isScanning = false }
        }
    }

    func cancelScan() {
        activeProgress?.cancel()
        activeProgress = nil
        isScanning = false
        scannedURL = nil
    }

    func rescan() {
        if let scannedURL { scan(scannedURL) }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        panel.message = "Choose a folder to scan"
        if panel.runModal() == .OK, let url = panel.url { scan(url) }
    }

    private func addRecent(_ url: URL) {
        recents.removeAll { $0.path == url.path }
        recents.insert(url, at: 0)
        recents = Array(recents.prefix(8))
        UserDefaults.standard.set(recents.map(\.path), forKey: recentsKey)
    }

    // MARK: Navigation

    func zoom(to node: FileNode) {
        guard node.isDirectory else { return }
        zoomRoot = node
        if let selection, !selection.isDescendant(of: node) { self.selection = nil }
    }

    func zoomOut() {
        if let parent = zoomRoot?.parent { zoom(to: parent) }
    }

    /// Double-click in the treemap: zoom one level deeper, toward the clicked item.
    func drillDown(toward node: FileNode) {
        guard let zoomRoot else { return }
        var step = node
        while let parent = step.parent, parent !== zoomRoot { step = parent }
        guard step.parent === zoomRoot, step.isDirectory, !step.children.isEmpty else { return }
        zoom(to: step)
    }

    func selectFromTreemap(_ node: FileNode) {
        selection = node
        var ancestor = node.parent
        while let current = ancestor, current !== zoomRoot {
            expanded.insert(current.id)
            ancestor = current.parent
        }
        revealToken += 1
    }

    /// Double-click / Return in the sidebar.
    func open(_ node: FileNode) {
        if node.isDirectory, !node.children.isEmpty {
            zoom(to: node)
        } else {
            revealInFinder(node)
        }
    }

    func toggleExpanded(_ node: FileNode) {
        if expanded.contains(node.id) { expanded.remove(node.id) } else { expanded.insert(node.id) }
    }

    /// The sidebar's rows: the zoomed folder's contents, plus the contents of any expanded folders,
    /// largest first by the current measure.
    func visibleRows() -> [OutlineRow] {
        guard let zoomRoot else { return [] }
        let measure = measure
        func ordered(_ children: [FileNode]) -> [FileNode] {
            measure == .onDisk ? children : children.sorted { $0.size(measure) > $1.size(measure) }
        }
        var rows: [OutlineRow] = []
        func add(_ node: FileNode, depth: Int) {
            rows.append(OutlineRow(node: node, depth: depth))
            if node.isDirectory, expanded.contains(node.id) {
                for child in ordered(node.children) { add(child, depth: depth + 1) }
            }
        }
        for child in ordered(zoomRoot.children) { add(child, depth: 0) }
        return rows
    }

    // MARK: Actions

    func revealInFinder(_ node: FileNode) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: node.path)])
    }

    func copyPath(_ node: FileNode) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(node.friendlyPath, forType: .string)
    }

    // MARK: Cleanup

    /// Opens the confirmation sheet for moving `nodes` to the Trash.
    func requestTrash(_ nodes: [FileNode]) {
        guard !nodes.isEmpty, !isCleaning else { return }
        pendingCleanup = CleanupPlan.make(for: nodes, scanRoot: scanRoot)
    }

    func performCleanup(_ plan: CleanupPlan) {
        guard let scanRoot, !plan.items.isEmpty else { return }
        isCleaning = true
        // Remember where to zoom back to if the zoomed folder is being removed.
        let fallbackZoom: FileNode? = zoomRoot.flatMap { zoom in
            plan.items.first { zoom === $0.node || zoom.isDescendant(of: $0.node) }?.node.parent
        }
        Task {
            let result = await Cleanup.perform(plan, scanRoot: scanRoot, trasher: trasher)
            if let fallbackZoom { zoomRoot = fallbackZoom }
            if let selection, plan.items.contains(where: { selection === $0.node || selection.isDescendant(of: $0.node) }) {
                self.selection = nil
            }
            sizesMayBeStale = sizesMayBeStale || result.sizesMayBeStale
            if !result.moved.isEmpty {
                let count = result.moved.count
                cleanupMessage = "Moved \(count == 1 ? "1 item" : "\(count) items") (\(formatBytes(result.bytesMoved))) to the Trash. "
                    + "Empty the Trash to free about \(formatBytes(result.reclaimableMoved))."
            }
            if !result.failures.isEmpty {
                errorMessage = "Couldn't move \(result.failures.count == 1 ? "1 item" : "\(result.failures.count) items") to the Trash:\n\n"
                    + result.failures.map { "\($0.path): \($0.message)" }.joined(separator: "\n")
            }
            treeVersion += 1
            isCleaning = false
            refreshDisk()
        }
    }

    // MARK: Disk & permissions

    func refreshDisk() {
        Task.detached(priority: .utility) {
            let summary = DiskLayout.load()
            await MainActor.run { self.diskSummary = summary }
        }
    }

    func diskSegments() -> [DiskSegment] {
        _ = treeVersion // recompute after cleanups
        guard let diskSummary else { return [] }
        let scanned = scanIsOnDataVolume ? scanRoot?.reclaimableSize : nil
        return DiskBarModel.segments(for: diskSummary, scannedBytes: scanned,
                                     scanName: scanRoot?.displayName ?? "",
                                     wholeVolume: isWholeDiskScan,
                                     unreadableFolders: stats?.unreadablePaths.count ?? 0)
    }

    func openFullDiskAccessSettings() {
        FullDiskAccess.openSettings()
    }

    func recheckFullDiskAccess() {
        hasFullDiskAccess = FullDiskAccess.isGranted()
    }

    /// macOS often applies a new Full Disk Access grant only after the app restarts.
    func relaunch() {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
