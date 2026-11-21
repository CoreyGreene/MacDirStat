import Foundation

/// Moves items to the Trash. A protocol so tests can use a pretend Trash instead of the real one.
protocol Trasher: Sendable {
    /// Moves `url` to the Trash and returns where it ended up.
    func trash(_ url: URL) throws -> URL?
}

/// The real Trash, via `FileManager.trashItem`. Never deletes anything permanently.
/// Design rule (decided 2026-11-21): MacDirStat is Trash-only. Don't add a permanent-delete path.
struct SystemTrash: Trasher {
    func trash(_ url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }
}

/// One item that went to the Trash: enough to put it back.
struct TrashRecord {
    let node: FileNode
    let originalPath: String
    let originalName: String
    /// Where it landed in the Trash (nil if the Trash didn't say, which makes it impossible to undo).
    let trashedURL: URL?
}

struct CleanupFailure {
    let path: String
    let message: String
}

/// The outcome of moving a set of items to the Trash.
struct CleanupResult {
    typealias Failure = CleanupFailure

    var moved: [TrashRecord] = []
    var failures: [Failure] = []
    var bytesMoved: Int64 = 0
    var reclaimableMoved: Int64 = 0
    /// Some moved items shared blocks with other files, so nearby reclaimable sizes need a rescan.
    var sizesMayBeStale = false
}

enum Cleanup {
    /// Moves each plan item to the Trash (off the main thread), then updates the tree on the main actor.
    /// Items that fail are left in place and reported; the rest still move.
    @MainActor
    static func perform(_ plan: CleanupPlan, scanRoot: FileNode, trasher: Trasher) async -> CleanupResult {
        var result = CleanupResult()
        for item in plan.items {
            let node = item.node
            let path = node.path
            let outcome: Result<URL?, Error> = await Task.detached(priority: .userInitiated) {
                Result { try trasher.trash(URL(fileURLWithPath: path)) }
            }.value

            switch outcome {
            case let .success(trashedURL):
                let stale = TreeEditor.involvesSharedBlocks(node)
                let sizes = TreeEditor.Sizes(of: node)
                TreeEditor.detach(node)
                // If the Trash is inside the scan (e.g. scanning your home folder), show the item there.
                if let trashedURL,
                   let trashFolder = TreeEditor.find(trashedURL.deletingLastPathComponent().path, under: scanRoot),
                   trashFolder.isDirectory, !trashFolder.unreadable {
                    TreeEditor.attach(node, to: trashFolder, as: trashedURL.lastPathComponent)
                }
                result.moved.append(TrashRecord(node: node, originalPath: path, originalName: sizes.name,
                                                trashedURL: trashedURL))
                result.bytesMoved += sizes.allocated
                result.reclaimableMoved += sizes.reclaimable
                result.sizesMayBeStale = result.sizesMayBeStale || stale
            case let .failure(error):
                result.failures.append(.init(path: node.friendlyPath, message: describe(error)))
            }
        }
        return result
    }

    /// The outcome of putting items back.
    struct RestoreResult {
        var restored: [TrashRecord] = []
        var failures: [CleanupFailure] = []
    }

    /// Moves trashed items back to where they were and puts them back in the tree. Never overwrites:
    /// if something new is at the original location, that item stays in the Trash.
    @MainActor
    static func restore(_ records: [TrashRecord], scanRoot: FileNode) async -> RestoreResult {
        var result = RestoreResult()
        for record in records {
            let display = Firmlinks.shared.displayPath(record.originalPath)
            guard let trashedURL = record.trashedURL else {
                result.failures.append(.init(path: display, message: "The Trash didn't say where it put this item."))
                continue
            }
            let original = URL(fileURLWithPath: record.originalPath)
            let outcome: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    let fm = FileManager.default
                    guard fm.fileExists(atPath: trashedURL.path) else {
                        throw RestoreError.goneFromTrash
                    }
                    guard !fm.fileExists(atPath: original.path) else { throw RestoreError.somethingInTheWay }
                    guard fm.fileExists(atPath: original.deletingLastPathComponent().path) else {
                        throw RestoreError.folderGone
                    }
                    try fm.moveItem(at: trashedURL, to: original)
                }
            }.value

            switch outcome {
            case .success:
                if record.node.parent != nil { TreeEditor.detach(record.node) }
                if let folder = TreeEditor.find((record.originalPath as NSString).deletingLastPathComponent, under: scanRoot) {
                    TreeEditor.attach(record.node, to: folder, as: record.originalName)
                } else {
                    record.node.name = record.originalName
                }
                result.restored.append(record)
            case let .failure(error):
                result.failures.append(.init(path: display, message: (error as? RestoreError)?.message ?? describe(error)))
            }
        }
        return result
    }

    enum RestoreError: Error {
        case goneFromTrash, somethingInTheWay, folderGone

        var message: String {
            switch self {
            case .goneFromTrash: "It's no longer in the Trash (the Trash may have been emptied)."
            case .somethingInTheWay: "Something new is at its original location, so it was left in the Trash."
            case .folderGone: "The folder it came from no longer exists, so it was left in the Trash."
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileWriteNoPermissionError {
            return "You don't have permission to move it (it may belong to another user or to macOS)."
        }
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileNoSuchFileError {
            return "It's no longer there. It may have been moved or deleted since the scan."
        }
        return nsError.localizedDescription
    }
}
