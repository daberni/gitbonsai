import Foundation
import GitEngine

/// What the conflict view loads: one conflicted file with its sides and the merge tool git would open, whether a file still has a conflict, and the word merges of a text conflict. It owns the loads and reports through `onEvent`; showing another file stops the load before, so a late answer never arrives.
@MainActor
package final class ConflictModel {
    package enum Event {
        /// The tool `git mergetool --gui` opens in this repository; nil when git names none.
        /// `changes` is, for a file one side deleted, what the other side changed against the base, and for a resolved file its changes against ours; nil otherwise or when there are none.
        /// `file` is what the working tree held just before the conflict was read; nil when it holds no plain file there.
        case loaded(Conflict, mergeTool: String?, changes: FileDiff?, file: Data?)
        /// The path asked for is no longer unmerged.
        case noConflict(String)
        case failed(path: String, Error)
        /// A check found the path without conflict stages any more: resolved here or elsewhere.
        case resolved(String)
    }

    package var onEvent: ((Event) -> Void)?

    /// The worktree the panel shows; another worktree gets new models.
    private let worktree: Worktree
    private var task: Task<Void, Never>?

    package init(worktree: Worktree) {
        self.worktree = worktree
    }

    /// `isResolved` is what the status says about the file: then its resolution on disk is loaded instead of the merge of its sides.
    package func show(path: String, isResolved: Bool) {
        cancel()
        let worktree = worktree
        task = Task { [weak self] in
            async let mergeToolName = MergeTools.name(in: worktree)
            let file = await worktree.fileOfConflict(at: path)
            let conflict: Result<Conflict, Error>
            do { conflict = .success(isResolved ? try await worktree.resolvedConflict(at: path) : try await worktree.conflict(at: path)) } catch { conflict = .failure(error) }
            var changes: FileDiff?
            if case .success(let conflict) = conflict, let side = conflict.keptSide, conflict.stages.base != nil {
                changes = try? await worktree.diff(ofConflict: path, side: side == .ours ? .ours : .theirs)
            } else if case .success(let conflict) = conflict, case .resolved = conflict.content {
                changes = try? await worktree.diffAgainstOurs(ofConflict: path)
            }
            let mergeTool = await mergeToolName
            guard let self, !Task.isCancelled else { return }
            switch conflict {
            case .success(let conflict): onEvent?(.loaded(conflict, mergeTool: mergeTool, changes: changes, file: file))
            case .failure(let error as NoConflict): onEvent?(.noConflict(error.path))
            case .failure(let error): onEvent?(.failed(path: path, error))
            }
        }
    }

    /// Reports `.resolved` once the path has no conflict stages left. Stages that cannot be read say nothing about the file and report nothing.
    package func checkResolved(_ path: String) {
        let worktree = worktree
        Task { [weak self] in
            guard let stages = try? await worktree.conflictStages(), stages[path] == nil else { return }
            self?.onEvent?(.resolved(path))
        }
    }

    /// Asks git for the word merge of every conflict of the session git has not answered for yet, each time the file is shown.
    package func findWordMerges(for session: ConflictSession) {
        let worktree = worktree
        Task { await session.findWordMerges(in: worktree) }
    }

    /// The view closed: a conflict still loading stops and reports nothing.
    package func cancel() {
        task?.cancel()
        task = nil
    }
}

extension Worktree {
    /// What the file of a conflict holds on disk; nil when there is none or it is no plain file.
    func fileOfConflict(at path: String) async -> Data? {
        await Task.detached { try? contents(ofFile: path) }.value
    }
}
