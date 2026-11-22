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
    /// Selected items, in the order they were picked. The last one is the "primary" selection.
    var selectedNodes: [FileNode] = []
    var selection: FileNode? {
        get { selectedNodes.last }
        set { selectedNodes = newValue.map { [$0] } ?? [] }
    }
    /// Set to preview a file with Quick Look.
    var quickLookURL: URL?
    private(set) var expanded: Set<ObjectIdentifier> = []
    /// Which size the list and treemap show.
    /// Reclaimable by default: the app is for deciding what to delete. (The key changed when the default did,
    /// so an earlier saved "On Disk" choice doesn't stick.)
    var measure: SizeMeasure = .reclaimable {
        didSet { UserDefaults.standard.set(measure.rawValue, forKey: Self.measureKey) }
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

    // History
    /// Saved scans of the current folder, newest first.
    private(set) var history: [ScanSnapshot] = []

    // Comparison
    private(set) var comparison: Comparison?
    private(set) var isComparing = false
    var colorMode: ColorMode = .type
    /// WinDirStat-style cushion shading in the treemap (on by default).
    var cushionShading = UserDefaults.standard.object(forKey: "cushionShading") as? Bool ?? true {
        didSet { UserDefaults.standard.set(cushionShading, forKey: "cushionShading") }
    }
    enum SidebarTab: String { case files, changes, untouched }
    var sidebarTab: SidebarTab = .files
    var untouchedFilter = UntouchedFilter()

    /// Big & untouched items in the current scan (see `UntouchedFilter`).
    func untouchedMatches() -> [FileNode] {
        _ = treeVersion
        guard let scanRoot else { return [] }
        return untouchedFilter.matches(in: scanRoot, measure: measure)
    }
    var saveScans: Bool = UserDefaults.standard.object(forKey: "saveScans") as? Bool ?? true {
        didSet { UserDefaults.standard.set(saveScans, forKey: "saveScans") }
    }
    /// Opened on first use, so nothing is created on disk until a scan finishes.
    @ObservationIgnored private var openedHistoryStore: HistoryStore?
    @ObservationIgnored var historyStoreOverride: HistoryStore?
    var historyStore: HistoryStore? {
        if let historyStoreOverride { return historyStoreOverride }
        if openedHistoryStore == nil { openedHistoryStore = try? HistoryStore() }
        return openedHistoryStore
    }
    /// The window's undo manager, so Edit › Undo (⌘Z) can put trashed items back.
    @ObservationIgnored weak var undoManager: UndoManager?
    /// The latest cleanup or undo task (tests await it).
    @ObservationIgnored private(set) var pendingWork: Task<Void, Never>?
    @ObservationIgnored private var activeProgress: ScanProgress?
    @ObservationIgnored private let recentsKey = "recentFolders"

    private static let measureKey = "sizeMeasure.v2"

    init() {
        recents = (UserDefaults.standard.stringArray(forKey: recentsKey) ?? []).map { URL(fileURLWithPath: $0) }
        refreshDisk()
        measure = UserDefaults.standard.string(forKey: Self.measureKey).flatMap(SizeMeasure.init(rawValue:)) ?? .reclaimable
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
        history = []
        comparison = nil
        if colorMode == .growth { colorMode = .type }
        sidebarTab = .files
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
                self.adopt(root: root, stats: stats)
                self.saveSnapshot(root: root, stats: stats)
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

    /// Shows a finished scan. Old undo steps refer to the previous tree, so they're cleared.
    func adopt(root: FileNode, stats: ScanStats) {
        scanRoot = root
        zoomRoot = root
        self.stats = stats
        undoManager?.removeAllActions(withTarget: self)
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
        selectedNodes.removeAll { !$0.isDescendant(of: node) }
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

    /// Treemap click. With `extending` (⌘-click), adds or removes the item instead of replacing the selection.
    func selectFromTreemap(_ node: FileNode, extending: Bool = false) {
        if extending {
            if let index = selectedNodes.firstIndex(where: { $0 === node }) {
                selectedNodes.remove(at: index)
                return
            }
            selectedNodes.append(node)
        } else {
            selection = node
        }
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

    /// Totals for the current selection (items inside other selected folders counted once).
    var selectionSummary: (count: Int, onDisk: Int64, reclaimable: Int64)? {
        _ = treeVersion
        guard selectedNodes.count > 1 else { return nil }
        let top = CleanupPlan.topLevel(selectedNodes)
        return (top.count, top.reduce(0) { $0 + $1.allocatedSize }, top.reduce(0) { $0 + $1.reclaimableSize })
    }

    @discardableResult
    func performCleanup(_ plan: CleanupPlan) -> Task<Void, Never>? {
        guard let scanRoot, !plan.items.isEmpty else { return nil }
        isCleaning = true
        // Remember where to zoom back to if the zoomed folder is being removed.
        let fallbackZoom: FileNode? = zoomRoot.flatMap { zoom in
            plan.items.first { zoom === $0.node || zoom.isDescendant(of: $0.node) }?.node.parent
        }
        // Register Undo now (UndoManager needs it during the current event, or during a redo); the
        // records are filled in when the move finishes.
        let records = RecordBox()
        registerUndo(of: records, count: plan.items.count)
        let task = Task {
            let result = await Cleanup.perform(plan, scanRoot: scanRoot, trasher: trasher)
            records.records = result.moved
            if let fallbackZoom { zoomRoot = fallbackZoom }
            selectedNodes.removeAll { selected in
                plan.items.contains { selected === $0.node || selected.isDescendant(of: $0.node) }
            }
            sizesMayBeStale = sizesMayBeStale || result.sizesMayBeStale
            if !result.moved.isEmpty {
                let count = result.moved.count
                cleanupMessage = "Moved \(count == 1 ? "1 item" : "\(count) items") (\(formatBytes(result.bytesMoved))) to the Trash. "
                    + "Empty the Trash to free about \(formatBytes(result.reclaimableMoved)). ⌘Z puts it back."
            }
            if !result.failures.isEmpty {
                errorMessage = "Couldn't move \(result.failures.count == 1 ? "1 item" : "\(result.failures.count) items") to the Trash:\n\n"
                    + result.failures.map { "\($0.path): \($0.message)" }.joined(separator: "\n")
            }
            treeVersion += 1
            isCleaning = false
            refreshDisk()
        }
        pendingWork = task
        return task
    }

    /// Edit › Undo puts the items back; Redo moves them to the Trash again (they were already confirmed).
    private func registerUndo(of box: RecordBox, count: Int) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { _ = model.undoTrash(box.records) }
        }
        undoManager.setActionName(count == 1 ? "Move to Trash" : "Move \(count) Items to Trash")
    }

    /// Holds a cleanup's records once they exist, for an undo step registered before they did.
    private final class RecordBox { var records: [TrashRecord] = [] }

    @discardableResult
    func undoTrash(_ records: [TrashRecord]) -> Task<Void, Never>? {
        guard let scanRoot else { return nil }
        isCleaning = true
        // Register Redo right away: UndoManager only counts registrations made *during* an undo as redo,
        // and the restore below finishes later.
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { _ = model.redoTrash(records) }
        }
        undoManager?.setActionName(records.count == 1 ? "Move to Trash" : "Move \(records.count) Items to Trash")
        let task = Task {
            let result = await Cleanup.restore(records, scanRoot: scanRoot)
            if !result.restored.isEmpty {
                let count = result.restored.count
                cleanupMessage = "Put back \(count == 1 ? "1 item" : "\(count) items") from the Trash."
                selectedNodes = result.restored.map(\.node)
                revealToken += 1
            }
            if !result.failures.isEmpty {
                errorMessage = "Couldn't put \(result.failures.count == 1 ? "1 item" : "\(result.failures.count) items") back:\n\n"
                    + result.failures.map { "\($0.path): \($0.message)" }.joined(separator: "\n")
            }
            treeVersion += 1
            isCleaning = false
            refreshDisk()
        }
        pendingWork = task
        return task
    }

    /// Redo: move the items that were put back to the Trash again (already confirmed once).
    @discardableResult
    func redoTrash(_ records: [TrashRecord]) -> Task<Void, Never>? {
        let backInPlace = records.filter { $0.node.path == $0.originalPath && FileManager.default.fileExists(atPath: $0.originalPath) }
        let plan = CleanupPlan(items: backInPlace.map { .init(node: $0.node, warnings: []) }, blocked: [])
        return performCleanup(plan)
    }

    // MARK: History

    /// Saves the scan (copied on the main thread, written in the background), then reloads the history list.
    @discardableResult
    func saveSnapshot(root: FileNode, stats: ScanStats) -> Task<Void, Never>? {
        guard let store = historyStore else { return nil }
        guard saveScans else { return loadHistory() }
        let capture = store.capture(root: root, stats: stats)
        let task = Task {
            let saved = await Task.detached(priority: .utility) { try? store.save(capture) }.value
            if saved == nil { cleanupMessage = "Couldn't save this scan to history." }
            await loadHistory()?.value
        }
        pendingWork = task
        return task
    }

    @discardableResult
    func loadHistory() -> Task<Void, Never>? {
        guard let store = historyStore, let rootPath = scanRoot?.friendlyPath else {
            history = []
            return nil
        }
        return Task {
            let snapshots = await Task.detached(priority: .utility) { (try? store.snapshots(of: rootPath)) ?? [] }.value
            if scanRoot?.friendlyPath == rootPath { history = snapshots }
        }
    }

    func deleteSnapshot(_ snapshot: ScanSnapshot) {
        guard let store = historyStore else { return }
        try? store.delete(snapshotID: snapshot.id)
        history.removeAll { $0.id == snapshot.id }
    }

    // MARK: Comparing

    /// Compares an earlier snapshot with the current scan (or with `newer`, another snapshot).
    @discardableResult
    func compare(with baseline: ScanSnapshot, newer: ScanSnapshot? = nil) -> Task<Void, Never>? {
        guard let store = historyStore, let root = scanRoot else { return nil }
        let measure = measure
        let rootPath = root.friendlyPath
        // The live side is copied now, on the main thread (the tree may change while we work).
        let live = newer == nil ? HistoryStore.entries(from: store.capture(root: root, stats: stats ?? ScanStats())) : nil
        isComparing = true
        let task = Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                ((try? store.entries(of: baseline.id)) ?? [:], newer.flatMap { try? store.entries(of: $0.id) })
            }.value
            guard scanRoot === root, root.friendlyPath == rootPath else { isComparing = false; return }
            comparison = Comparison.make(baseline: baseline, newer: newer, before: loaded.0,
                                         after: loaded.1 ?? live ?? [:], root: root, measure: measure)
            colorMode = .growth
            sidebarTab = .changes
            isComparing = false
            treeVersion += 1
        }
        pendingWork = task
        return task
    }

    /// Recomputes the comparison (e.g. after switching On Disk / Reclaimable / File Size).
    func refreshComparison() {
        guard let comparison else { return }
        compare(with: comparison.baseline, newer: comparison.newer)
    }

    func endComparison() {
        comparison = nil
        if colorMode == .growth { colorMode = .type }
        if sidebarTab == .changes { sidebarTab = .files }
        treeVersion += 1
    }

    /// Selects the changed item in the tree, if it's still there.
    func reveal(_ change: SnapshotDiff.Change) {
        guard let root = scanRoot, let node = TreeEditor.find(change.path, under: root) else { return }
        if let zoomRoot, !node.isDescendant(of: zoomRoot) { zoom(to: root) }
        selectFromTreemap(node)
    }

    /// Selects a node anywhere in the tree, zooming back out if it's outside the current view.
    func reveal(_ node: FileNode) {
        guard let root = scanRoot, node.isDescendant(of: root) else { return }
        if let zoomRoot, !node.isDescendant(of: zoomRoot) { zoom(to: root) }
        selectFromTreemap(node)
    }

    // MARK: Inspect

    func toggleQuickLook() {
        if quickLookURL != nil {
            quickLookURL = nil
        } else if let selection {
            quickLookURL = URL(fileURLWithPath: selection.path)
        }
    }

    func open(file node: FileNode) {
        NSWorkspace.shared.open(URL(fileURLWithPath: node.path))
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
