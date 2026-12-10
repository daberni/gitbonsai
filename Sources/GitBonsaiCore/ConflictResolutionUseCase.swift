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
        /// The merged text of one file, written and staged.
        case result(path: String, text: String, encoding: MergeDocument.Encoding)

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
            case .result(let path, _, _): [path]
            }
        }

        fileprivate func write(in worktree: Worktree) async throws {
            switch self {
            case .take(let side, let paths): try await worktree.resolveConflicts(paths, taking: side)
            case .keep(let paths): try await worktree.keepConflictedFiles(paths)
            case .delete(let paths): try await worktree.resolveConflictsByDeleting(paths)
            case .markResolved(let paths): try await worktree.markConflictsResolved(paths)
            case .restoreMarkers(let paths): try await worktree.restoreConflictMarkers(paths)
            case .result(let path, let text, let encoding): try await worktree.resolveConflict(path, with: text, encoding: encoding)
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
}
