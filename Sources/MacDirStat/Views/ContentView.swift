import QuickLook
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @State private var isDropTargeted = false
    @AppStorage("showInspector") private var showInspector = true

    private var errorTitle: String {
        let message = model.errorMessage ?? ""
        if message.hasPrefix("Couldn't move") { return "Move to Trash" }
        if message.hasPrefix("Couldn't put") { return "Undo Move to Trash" }
        return "Scan failed"
    }

    var body: some View {
        Group {
            if model.isScanning {
                ScanningView()
            } else if model.scanRoot != nil {
                VStack(spacing: 0) {
                    FullDiskAccessBanner()
                    DiskBarView()
                    Divider()
                    // Every pane asks for all the height it can get; otherwise the split view shrinks to its
                    // panes' minimum sizes and the list collapses.
                    HSplitView {
                        SidebarView()
                            .frame(minWidth: 240, idealWidth: 300, maxWidth: 600, maxHeight: .infinity)
                        VStack(spacing: 0) {
                            BreadcrumbBar()
                            Divider()
                            TreemapView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            Divider()
                            LegendBar()
                        }
                        .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(1) // extra width goes to the treemap, so the list starts narrow
                        if showInspector {
                            InspectorView()
                                .frame(minWidth: 260, idealWidth: 300, maxWidth: 440, maxHeight: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    StatusBar()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    FullDiskAccessBanner()
                    DiskBarView()
                    Divider()
                    EmptyStateView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(model.isWholeDiskScan ? "Macintosh HD" : (model.scannedURL?.lastPathComponent ?? "MacDirStat"))
        .navigationSubtitle(model.scannedURL.map { Firmlinks.shared.displayPath($0.path) } ?? "")
        .toolbar {
            ToolbarItem {
                @Bindable var model = model
                Picker("Size by", selection: $model.measure) {
                    ForEach(SizeMeasure.allCases) { measure in
                        Text(measure.label).tag(measure).help(measure.explanation)
                    }
                }
                .pickerStyle(.segmented)
                .help("What block and row sizes mean: On Disk (like du), Reclaimable (what deleting frees), File Size (like Finder)")
            }
            ToolbarItem {
                @Bindable var model = model
                Picker("Color", selection: $model.colorMode) {
                    ForEach(ColorMode.allCases.filter { $0 != .growth || model.comparison != nil }) { mode in
                        Text(mode.label).tag(mode).help(mode.explanation)
                    }
                }
                .pickerStyle(.segmented)
                .help("Color blocks by file type, by age (last modified), by when they were last used, or by growth while comparing scans")
            }
            ToolbarItem {
                @Bindable var model = model
                Toggle(isOn: $model.cushionShading) {
                    Label("Cushions", systemImage: "circle.lefthalf.filled")
                }
                .toggleStyle(.button)
                .help("Cushion shading: light each block like a pillow, WinDirStat style, so folders show as bumps (⌥⌘C)")
            }
            ToolbarItemGroup {
                Button {
                    showInspector.toggle()
                } label: {
                    Label("Info", systemImage: "sidebar.trailing")
                }
                .keyboardShortcut("i")
                .help("Show or hide details for the selected item (⌘I)")
                LocationMenu()
                Button {
                    model.rescan()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .help("Rescan (⌘R)")
                .disabled(model.scannedURL == nil || model.isScanning)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.scan(url)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .background(Color.accentColor.opacity(0.08))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .sheet(item: Binding(get: { model.pendingCleanup }, set: { model.pendingCleanup = $0 })) { plan in
            CleanupSheet(plan: plan)
        }
        .quickLookPreview(Binding(get: { model.quickLookURL }, set: { model.quickLookURL = $0 }))
        .onAppear { model.undoManager = undoManager }
        .onChange(of: model.measure) { model.refreshComparison() }
        .onChange(of: undoManager) { model.undoManager = undoManager }
        .alert(errorTitle, isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

/// The "drop list": quick locations, recent folders and a folder picker.
struct LocationMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Section("Locations") {
                ForEach(model.quickLocations) { location in
                    Button { model.scan(location.url) } label: { Label(location.name, systemImage: location.symbol) }
                }
            }
            if !model.recents.isEmpty {
                Section("Recent") {
                    ForEach(model.recents, id: \.path) { url in
                        Button(Firmlinks.isDataVolumeRoot(url.path) ? "Macintosh HD" : url.path) { model.scan(url) }
                    }
                }
            }
            Divider()
            Button("Choose Folder…") { model.chooseFolder() }
        } label: {
            Label("Scan Folder", systemImage: "folder.badge.gearshape")
        }
        .help("Pick a folder to scan (⌘O)")
    }
}

struct EmptyStateView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "square.grid.3x3.middle.filled")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text("Pick a folder to scan").font(.title2.weight(.semibold))
                Text("Drop a folder anywhere in this window, or choose one below.")
                    .foregroundStyle(.secondary)
            }
            Button {
                model.scan(URL(fileURLWithPath: DiskLayout.dataVolumePath))
            } label: {
                Label("Scan Macintosh HD", systemImage: "internaldrive")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .help("Scans every file on the startup disk's Data volume (system files are shown as one block in the bar above).")
            HStack(spacing: 10) {
                ForEach(model.quickLocations.filter { $0.name != "Macintosh HD" }) { location in
                    Button { model.scan(location.url) } label: {
                        Label(location.name, systemImage: location.symbol)
                    }
                    .controlSize(.large)
                }
            }
            Button("Choose Folder…") { model.chooseFolder() }
                .controlSize(.large)

            if !model.recents.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recent").font(.headline).foregroundStyle(.secondary)
                    ForEach(model.recents.prefix(5), id: \.path) { url in
                        Button(Firmlinks.isDataVolumeRoot(url.path) ? "Macintosh HD" : url.path) { model.scan(url) }
                            .buttonStyle(.link)
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ScanningView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text("Scanning \(model.isWholeDiskScan ? "Macintosh HD" : (model.scannedURL?.lastPathComponent ?? ""))…")
                .font(.title3.weight(.semibold))
            Text("\(model.progressFiles.formatted()) files · \(formatBytes(model.progressBytes))")
                .monospacedDigit()
            Text(Firmlinks.shared.displayPath(model.progressPath))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 600)
            Button("Cancel") { model.cancelScan() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct BreadcrumbBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Button { model.zoomOut() } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.borderless)
                .disabled(model.zoomRoot?.parent == nil)
                .help("Enclosing folder (⌘↑)")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if let zoomRoot = model.zoomRoot {
                        let lineage = zoomRoot.lineage
                        ForEach(lineage) { node in
                            Button(node.displayName) { model.zoom(to: node) }
                                .buttonStyle(.borderless)
                                .fontWeight(node === zoomRoot ? .semibold : .regular)
                            if node !== zoomRoot {
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            let _ = model.treeVersion
            if let zoomRoot = model.zoomRoot {
                Text("\(formatBytes(zoomRoot.size(model.measure))) \(model.measure.label.lowercased()) · \(zoomRoot.fileCount.formatted()) files")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(height: 30)
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model
    @State private var showUnreadable = false

    var body: some View {
        HStack(spacing: 14) {
            let _ = model.treeVersion
            if let message = model.cleanupMessage {
                Label(message, systemImage: "trash").foregroundStyle(.primary)
                if model.sizesMayBeStale {
                    Button("Rescan for exact sizes") { model.rescan() }
                        .buttonStyle(.link)
                        .help("Some removed items shared space with clones or hard links, which changes other files' reclaimable sizes.")
                }
                Divider().frame(height: 12)
            }
            if let selected = model.selectionSummary {
                Label("\(selected.count) selected · \(formatBytes(selected.onDisk)) on disk · frees ~\(formatBytes(selected.reclaimable))",
                      systemImage: "checklist")
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                Divider().frame(height: 12)
            }
            if let stats = model.stats, let root = model.scanRoot {
                Text("\(stats.files.formatted()) files · \(stats.directories.formatted()) folders · "
                     + "\(formatBytes(root.allocatedSize)) on disk · \(formatBytes(root.reclaimableSize)) reclaimable · "
                     + "\(formatBytes(root.logicalSize)) file size · "
                     + "scanned in \(String(format: "%.1f", stats.duration)) s")
                    .monospacedDigit()

                if !stats.unreadablePaths.isEmpty {
                    Button { showUnreadable.toggle() } label: {
                        Label("\(stats.unreadablePaths.count.formatted()) unreadable", systemImage: "lock.fill")
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $showUnreadable) { UnreadableList(paths: stats.unreadablePaths) }
                }
                if stats.hardLinkDuplicates > 0 {
                    Label("\(stats.hardLinkDuplicates.formatted()) hard links counted once", systemImage: "link")
                        .help("Hard-linked files share the same space on disk, so extra links count as 0 bytes (same as du).")
                }
                if stats.cloudPlaceholders > 0 {
                    Label("\(stats.cloudPlaceholders.formatted()) iCloud-only", systemImage: "icloud")
                        .help("Files stored in iCloud but not downloaded. They use almost no space on this Mac.")
                }
                if stats.otherVolumesSkipped > 0 {
                    Label("\(stats.otherVolumesSkipped) other volumes skipped", systemImage: "externaldrive")
                        .help("Folders on a different disk (mount points) aren't scanned.")
                }
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(.bar)
    }
}

private struct UnreadableList: View {
    @Environment(AppModel.self) private var model
    let paths: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Folders macOS wouldn't let us read").font(.headline)
            Text("Their sizes aren't included. Granting Full Disk Access usually fixes this.")
                .font(.callout).foregroundStyle(.secondary)
            List(paths.prefix(500), id: \.self) { path in
                Text(path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
            }
            .frame(width: 520, height: 240)
            Button("Open Full Disk Access Settings") { model.openFullDiskAccessSettings() }
        }
        .padding(14)
    }
}

/// Right-click menu shared by the sidebar and the treemap.
struct NodeMenu: View {
    @Environment(AppModel.self) private var model
    let nodes: [FileNode]

    init(nodes: [FileNode]) { self.nodes = nodes }
    init(node: FileNode) { self.nodes = [node] }

    var body: some View {
        if nodes.count == 1, let node = nodes.first {
            Button(node.isDirectory ? "Open in Finder" : "Open") { model.open(file: node) }
            if !node.isDirectory {
                Button("Quick Look") { model.selection = node; model.toggleQuickLook() }
            }
            Button("Reveal in Finder") { model.revealInFinder(node) }
            Button("Copy Path") { model.copyPath(node) }
            if node.isDirectory {
                Divider()
                Button("Zoom In") { model.zoom(to: node) }
                    .disabled(node.children.isEmpty)
                Button("Scan This Folder Only") { model.scan(URL(fileURLWithPath: node.path)) }
            }
            Divider()
            Button("Move to Trash…", role: .destructive) { model.requestTrash([node]) }
                .disabled(model.isCleaning)
        } else {
            Button("Reveal \(nodes.count) Items in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(nodes.map { URL(fileURLWithPath: $0.path) })
            }
            Button("Copy \(nodes.count) Paths") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(nodes.map(\.friendlyPath).joined(separator: "\n"), forType: .string)
            }
            Divider()
            Button("Move \(nodes.count) Items to Trash…", role: .destructive) { model.requestTrash(nodes) }
                .disabled(model.isCleaning)
        }
    }
}
