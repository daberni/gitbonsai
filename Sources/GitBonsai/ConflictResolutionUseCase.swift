import Foundation
import GitEngine

/// Resolves conflicted files: one write through the tab's queue, named by its git command, then a refresh, and a failure reported.
/// The conflict menus, the conflict view and its merge windows all resolve through here.
@MainActor
struct ConflictResolutionUseCase {
    enum Resolution {
        case take(ConflictSide, [String])
        case keep([String])
        case delete([String])
        case markResolved([String])
        case restoreMarkers([String])
        /// The merged text of one file, written and staged.
        case result(path: String, text: String, encoding: MergeDocument.Encoding)

        /// The git command the status line and the menu's tooltip name.
        var command: String {
            switch self {
            case .take(.ours, _): "git checkout --ours"
            case .take(.theirs, _): "git checkout --theirs"
            case .keep, .markResolved, .result: "git add"
            case .delete: "git rm"
            case .restoreMarkers: "git checkout -m"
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

    let viewModel: RepositoryViewModel
    let prompter: any Prompting

    /// True when git took the resolution; a failure has been reported.
    @discardableResult
    func resolve(_ resolution: Resolution) async -> Bool {
        let worktree = viewModel.worktree
        let command = resolution.command
        do {
            try await viewModel.write(operation: command) { try await resolution.write(in: worktree) }
            await viewModel.refresh(note: command)
            return true
        } catch {
            await viewModel.refresh(note: nil)
            prompter.report(error, title: LocalizedStringResource("failure.conflict.notResolved", defaultValue: "Conflict not resolved", bundle: .module))
            return false
        }
    }

    /// Waits for `git mergetool --gui` on the file; a failure has been reported.
    func openMergeTool(for path: String) async {
        do {
            _ = try await MergeTools.run(for: path, in: viewModel.worktree)
        } catch {
            prompter.report(error, title: LocalizedStringResource("failure.conflict.mergeToolFailed", defaultValue: "Merge tool failed", bundle: .module))
        }
    }
}
