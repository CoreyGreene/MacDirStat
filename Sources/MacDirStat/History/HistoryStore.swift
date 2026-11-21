import Foundation

/// One saved scan.
struct ScanSnapshot: Identifiable, Equatable {
    let id: Int64
    /// The scanned folder, as users know it (/Users/…).
    let rootPath: String
    let date: Date
    let duration: TimeInterval
    let files: Int
    let folders: Int
    let onDisk: Int64
    let reclaimable: Int64
    let logical: Int64
    let unreadableFolders: Int
    /// How many items were saved (the small ones are skipped).
    let entryCount: Int
}

/// Sizes of one saved item in a snapshot.
struct SnapshotEntry: Equatable {
    let isDirectory: Bool
    let onDisk: Int64
    let reclaimable: Int64
    let logical: Int64
    let files: Int
    let modified: Int64
}

/// Saves scans to SQLite so later scans can be compared with them ("what grew?").
///
/// To keep snapshots small, each one stores:
/// - every folder of at least `minimumFolderBytes`, plus all folders in the top `alwaysKeepDepth` levels
/// - every file of at least `minimumFileBytes`
/// Paths are stored once in a shared table, so repeat scans of the same disk cost only numbers.
final class HistoryStore: @unchecked Sendable {
    struct Thresholds {
        var minimumFolderBytes: Int64 = 1_000_000
        var minimumFileBytes: Int64 = 50_000_000
        var alwaysKeepDepth = 2
    }

    static let schemaVersion = 1
    let thresholds: Thresholds
    private let database: Database
    private let lock = NSLock()

    static var defaultLocation: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "MacDirStat/history.sqlite")
    }

    init(url: URL = HistoryStore.defaultLocation, thresholds: Thresholds = Thresholds()) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        database = try Database(path: url.path)
        self.thresholds = thresholds
        try migrate()
    }

    private func migrate() throws {
        guard database.userVersion < Self.schemaVersion else { return }
        try database.transaction {
            try database.execute("""
                CREATE TABLE IF NOT EXISTS paths (
                    id INTEGER PRIMARY KEY,
                    path TEXT NOT NULL UNIQUE
                );
                CREATE TABLE IF NOT EXISTS scans (
                    id INTEGER PRIMARY KEY,
                    root_path TEXT NOT NULL,
                    date REAL NOT NULL,
                    duration REAL NOT NULL,
                    files INTEGER NOT NULL,
                    folders INTEGER NOT NULL,
                    on_disk INTEGER NOT NULL,
                    reclaimable INTEGER NOT NULL,
                    logical INTEGER NOT NULL,
                    unreadable INTEGER NOT NULL,
                    entry_count INTEGER NOT NULL,
                    min_folder_bytes INTEGER NOT NULL,
                    min_file_bytes INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS scans_by_root ON scans(root_path, date);
                CREATE TABLE IF NOT EXISTS entries (
                    scan_id INTEGER NOT NULL REFERENCES scans(id) ON DELETE CASCADE,
                    path_id INTEGER NOT NULL REFERENCES paths(id),
                    is_dir INTEGER NOT NULL,
                    on_disk INTEGER NOT NULL,
                    reclaimable INTEGER NOT NULL,
                    logical INTEGER NOT NULL,
                    files INTEGER NOT NULL,
                    modified INTEGER NOT NULL,
                    PRIMARY KEY (scan_id, path_id)
                ) WITHOUT ROWID;
                PRAGMA user_version = \(Self.schemaVersion);
                """)
        }
    }

    // MARK: Saving

    /// A scan, copied out of the tree so it can be written on another thread while the tree changes.
    struct Capture: Sendable {
        struct Row: Sendable {
            let path: String
            let isDirectory: Bool
            let onDisk: Int64
            let reclaimable: Int64
            let logical: Int64
            let files: Int
            let modified: Int64
        }

        let rootPath: String
        let date: Date
        let stats: ScanStats
        let onDisk: Int64
        let reclaimable: Int64
        let logical: Int64
        let rows: [Row]
    }

    /// Copies what `save` needs out of the tree. Quick: small folders are skipped without visiting
    /// their contents.
    func capture(root: FileNode, stats: ScanStats, date: Date = Date()) -> Capture {
        let rows = select(root).map { node in
            Capture.Row(path: node.friendlyPath, isDirectory: node.isDirectory, onDisk: node.allocatedSize,
                        reclaimable: node.reclaimableSize, logical: node.logicalSize, files: node.fileCount,
                        modified: node.modified)
        }
        return Capture(rootPath: root.friendlyPath, date: date, stats: stats, onDisk: root.allocatedSize,
                       reclaimable: root.reclaimableSize, logical: root.logicalSize, rows: rows)
    }

    /// A capture as path → entry, the same shape `entries(of:)` returns, for comparing with the live scan.
    static func entries(from capture: Capture) -> [String: SnapshotEntry] {
        var result: [String: SnapshotEntry] = [:]
        result.reserveCapacity(capture.rows.count)
        for row in capture.rows {
            result[row.path] = SnapshotEntry(isDirectory: row.isDirectory, onDisk: row.onDisk, reclaimable: row.reclaimable,
                                             logical: row.logical, files: row.files, modified: row.modified)
        }
        return result
    }

    /// Saves a finished scan straight from the tree (tests, command line).
    @discardableResult
    func save(root: FileNode, stats: ScanStats, date: Date = Date()) throws -> ScanSnapshot {
        try save(capture(root: root, stats: stats, date: date))
    }

    /// Writes a captured scan. Safe to call from any thread.
    @discardableResult
    func save(_ capture: Capture) throws -> ScanSnapshot {
        lock.lock(); defer { lock.unlock() }
        let stats = capture.stats
        return try database.transaction {
            let findPath = try database.prepare("SELECT id FROM paths WHERE path = ?")
            let addPath = try database.prepare("INSERT INTO paths (path) VALUES (?)")
            let addEntry = try database.prepare("""
                INSERT INTO entries (scan_id, path_id, is_dir, on_disk, reclaimable, logical, files, modified)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """)
            try database.prepare("""
                INSERT INTO scans (root_path, date, duration, files, folders, on_disk, reclaimable, logical, unreadable,
                                   entry_count, min_folder_bytes, min_file_bytes)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """).run([capture.rootPath, capture.date.timeIntervalSince1970, stats.duration, stats.files,
                          stats.directories, capture.onDisk, capture.reclaimable, capture.logical,
                          stats.unreadablePaths.count, capture.rows.count, thresholds.minimumFolderBytes,
                          thresholds.minimumFileBytes])
            let scanID = database.lastInsertID

            for row in capture.rows {
                let path = row.path
                try findPath.bind([path])
                let pathID: Int64
                if try findPath.step() {
                    pathID = findPath.int64(0)
                } else {
                    try addPath.run([path])
                    pathID = database.lastInsertID
                }
                try addEntry.run([scanID, pathID, row.isDirectory ? 1 : 0, row.onDisk, row.reclaimable, row.logical,
                                  row.files, row.modified])
            }
            return ScanSnapshot(id: scanID, rootPath: capture.rootPath,
                                date: Date(timeIntervalSince1970: capture.date.timeIntervalSince1970),
                                duration: stats.duration, files: stats.files, folders: stats.directories,
                                onDisk: capture.onDisk, reclaimable: capture.reclaimable, logical: capture.logical,
                                unreadableFolders: stats.unreadablePaths.count, entryCount: capture.rows.count)
        }
    }

    /// The nodes worth keeping (see the type's description). The root is always kept.
    func select(_ root: FileNode) -> [FileNode] {
        var kept: [FileNode] = []
        var stack: [(FileNode, Int)] = [(root, 0)]
        while let (node, depth) = stack.popLast() {
            if node.isDirectory {
                guard depth <= thresholds.alwaysKeepDepth || node.allocatedSize >= thresholds.minimumFolderBytes else {
                    continue // nothing below a small folder can be big enough either
                }
                kept.append(node)
                for child in node.children { stack.append((child, depth + 1)) }
            } else if node.allocatedSize >= thresholds.minimumFileBytes || node.logicalSize >= thresholds.minimumFileBytes {
                kept.append(node)
            }
        }
        return kept
    }

    // MARK: Reading

    /// Snapshots of `rootPath` (familiar form), newest first. All snapshots if nil.
    func snapshots(of rootPath: String? = nil) throws -> [ScanSnapshot] {
        lock.lock(); defer { lock.unlock() }
        let sql = """
            SELECT id, root_path, date, duration, files, folders, on_disk, reclaimable, logical, unreadable, entry_count
            FROM scans \(rootPath == nil ? "" : "WHERE root_path = ?") ORDER BY date DESC, id DESC
            """
        return try database.query(sql, rootPath.map { [$0] } ?? []) { row in
            ScanSnapshot(id: row.int64(0), rootPath: row.string(1), date: Date(timeIntervalSince1970: row.double(2)),
                         duration: row.double(3), files: row.int(4), folders: row.int(5), onDisk: row.int64(6),
                         reclaimable: row.int64(7), logical: row.int64(8), unreadableFolders: row.int(9),
                         entryCount: row.int(10))
        }
    }

    /// Every saved item of a snapshot, by path.
    func entries(of snapshotID: Int64) throws -> [String: SnapshotEntry] {
        lock.lock(); defer { lock.unlock() }
        var result: [String: SnapshotEntry] = [:]
        let statement = try database.prepare("""
            SELECT p.path, e.is_dir, e.on_disk, e.reclaimable, e.logical, e.files, e.modified
            FROM entries e JOIN paths p ON p.id = e.path_id WHERE e.scan_id = ?
            """)
        try statement.bind([snapshotID])
        while try statement.step() {
            result[statement.string(0)] = SnapshotEntry(isDirectory: statement.int(1) != 0, onDisk: statement.int64(2),
                                                        reclaimable: statement.int64(3), logical: statement.int64(4),
                                                        files: statement.int(5), modified: statement.int64(6))
        }
        return result
    }

    func delete(snapshotID: Int64) throws {
        lock.lock(); defer { lock.unlock() }
        try database.transaction {
            try database.prepare("DELETE FROM scans WHERE id = ?").run([snapshotID])
            // Paths no other snapshot uses.
            try database.execute("DELETE FROM paths WHERE id NOT IN (SELECT DISTINCT path_id FROM entries)")
        }
    }

    /// Number of distinct paths stored (for tests and diagnostics).
    func pathCount() throws -> Int {
        lock.lock(); defer { lock.unlock() }
        return try database.query("SELECT COUNT(*) FROM paths") { $0.int(0) }.first ?? 0
    }
}
