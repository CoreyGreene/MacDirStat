import Foundation

/// Moves items to the Trash. A protocol so tests can use a pretend Trash instead of the real one.
protocol Trasher: Sendable {
    /// Moves `url` to the Trash and returns where it ended up.
    func trash(_ url: URL) throws -> URL?
}

/// The real Trash, via `FileManager.trashItem`. Never deletes anything permanently.
struct SystemTrash: Trasher {
    func trash(_ url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }
}

/// The outcome of moving a set of items to the Trash.
struct CleanupResult {
    struct Failure {
        let path: String
        let message: String
    }

    var moved: [(original: String, trashed: URL?)] = []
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
                result.moved.append((path, trashedURL))
                result.bytesMoved += sizes.allocated
                result.reclaimableMoved += sizes.reclaimable
                result.sizesMayBeStale = result.sizesMayBeStale || stale
            case let .failure(error):
                result.failures.append(.init(path: node.friendlyPath, message: describe(error)))
            }
        }
        return result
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
