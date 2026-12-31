import Foundation
import GitEngine

/// Resolves conflicted files: one write through the tab's queue, named by its git command, then a refresh, and throws on failure.
/// Every way of resolving a conflicted file goes through here.
@MainActor
package struct ConflictResolutionUseCase {
    package enum Resolution {
        case take(ConflictSide, [String])
        case keep([String])
        case delete([String])
        case markResolved([String])
        case restoreMarkers([String])
        /// The merged text of one file, written and staged. `replacing` is what the file held when its conflict was read, so a change made since then is not lost; nil writes in any case.
        case result(path: String, text: String, encoding: MergeDocument.Encoding, replacing: Data?)

        /// The git command the status line names.
        package var command: String {
            switch self {
            case .take(.ours, _): "git checkout --ours"
            case .take(.theirs, _): "git checkout --theirs"
            case .keep, .markResolved, .result: "git add"
            case .delete: "git rm"
            case .restoreMarkers: "git checkout -m"
            }
        }

        fileprivate var paths: [String] {
            switch self {
            case .take(_, let paths), .keep(let paths), .delete(let paths), .markResolved(let paths), .restoreMarkers(let paths): paths
            case .result(let path, _, _, _): [path]
            }
        }

        fileprivate func write(in worktree: Worktree) async throws {
            switch self {
            case .take(let side, let paths): try await worktree.resolveConflicts(paths, taking: side)
            case .keep(let paths): try await worktree.keepConflictedFiles(paths)
            case .delete(let paths): try await worktree.resolveConflictsByDeleting(paths)
            case .markResolved(let paths): try await worktree.markConflictsResolved(paths)
            case .restoreMarkers(let paths): try await worktree.restoreConflictMarkers(paths)
            case .result(let path, let text, let encoding, let expected): try await worktree.resolveConflict(path, with: text, encoding: encoding, replacing: expected)
            }
        }
    }

    private let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    package func resolve(_ resolution: Resolution) async throws {
        let worktree = context.worktree
        let command = resolution.command
        do {
            // The paths tell this write from one for other files waiting in the queue.
            try await context.write(operation: "\(command) \(resolution.paths)") { try await resolution.write(in: worktree) }
            await context.refresh(notes: [.command(command)])
        } catch {
            await context.refresh()
            throw error
        }
    }

    /// Takes git's word merge of every open conflict in each text file of `paths`, as the conflict view's wand does. A file left without conflicts is written and staged like "Mark as resolved"; any other keeps its progress in the session `session` hands out. Binary and one-sided conflicts are left alone. Returns the resolved paths.
    @MainActor
    package func mergeWords(in paths: [String], session: (Conflict, MergeDocument, _ file: Data?) -> ConflictSession) async throws -> [String] {
        let worktree = context.worktree
        var resolved: [String] = []
        for path in paths {
            let file = await worktree.fileOfConflict(at: path)
            let conflict = try await worktree.conflict(at: path)
            guard case .text(let document) = conflict.content else { continue }
            let current = session(conflict, document, file)
            await current.findWordMerges(in: worktree)
            current.mergeAllWords()
            if let text = current.resolution.text {
                try await resolve(.result(path: path, text: text, encoding: document.encoding, replacing: current.file))
                resolved.append(path)
            }
        }
        return resolved
    }
}
