import Foundation
import GitEngine

/// What staging and discarding leave to whoever runs them: the questions before something is lost, and what failed.
@MainActor
package protocol StagingDelegate: UseCaseDelegate {
    func stagingShouldDiscard(_ target: StagingUseCase.DiscardTarget) async -> Bool
    /// Discarding all changes of `scope` loses the changes to `files` tracked files; `untracked` files can go to the Trash along with them. Nil leaves everything.
    func stagingDiscardAllChoice(_ scope: StagingUseCase.DiscardScope, files: Int, untracked: Int) async -> StagingUseCase.DiscardAllChoice?
    func stagingDidFail(_ operation: StagingUseCase.Operation, _ failure: ActionRunner.Failure)
}

/// Moves changes between working tree and index, discards unstaged changes after asking, tells its delegate when that fails, and refreshes the tab afterwards.
@MainActor
package final class StagingUseCase {
    /// The index or the working tree changed; open diffs need to read them again.
    package var onChange: (() -> Void)?
    package weak var delegate: (any StagingDelegate)?
    let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    package enum Operation { case changeIndex, discard }

    /// The paths and extent of the changes the user is asked to discard.
    package enum DiscardTarget {
        case lines(path: String)
        case hunk(path: String)
        /// Tracked files lose their unstaged changes, untracked ones move to the Trash.
        case files(tracked: [String], untracked: [String])
    }

    func failed(_ operation: Operation) -> ActionRunner.FailureHandler {
        { failure in self.delegate?.stagingDidFail(operation, failure) }
    }

    package func stageAll() {
        guard let status = context.state.status else { return finish(.declined) }
        stage(status.unstaged.map(\.path))
    }

    package func unstageAll() {
        guard let status = context.state.status else { return finish(.declined) }
        unstage(status.staged.map(\.path))
    }

    package func fileKeyState(for files: [FileSelection]) -> FileKeyState {
        let conflicted = Set(context.state.status?.conflicted.map(\.path) ?? [])
        return FileKeyState(count: files.count, allStageable: !files.isEmpty && files.allSatisfy(\.isStageable), allUnstageable: !files.isEmpty && files.allSatisfy(\.isUnstageable), hasConflicts: files.contains { conflicted.contains($0.path) })
    }

    /// `completion` hears how the action ended, after the delegate, for the caller that started it.
    package func stage(_ paths: [String], completion: @escaping @MainActor (UseCaseOutcome) -> Void = { _ in }) {
        run("git add \(paths)", completion: completion) { try await $0.stage(paths) }
    }

    package func unstage(_ paths: [String], completion: @escaping @MainActor (UseCaseOutcome) -> Void = { _ in }) {
        run("git restore --staged \(paths)", completion: completion) { try await $0.unstage(paths) }
    }

    package func stage(_ hunk: DiffHunk, of file: FileDiff) {
        run("git apply --cached \(file.path) \(hunk.header)") { try await $0.apply(hunk, of: file, .stage) }
    }

    package func unstage(_ hunk: DiffHunk, of file: FileDiff) {
        run("git apply --cached -R \(file.path) \(hunk.header)") { try await $0.apply(hunk, of: file, .unstage) }
    }

    package func stage(lines: [Int: IndexSet], of file: FileDiff, in source: DiffSource) {
        run("git apply --cached \(file.path) \(lines)") { try await $0.apply(lines: lines, of: file, in: source, .stage) }
    }

    package func unstage(lines: [Int: IndexSet], of file: FileDiff) {
        run("git apply --cached -R \(file.path) \(lines)") { try await $0.apply(lines: lines, of: file, in: .staged, .unstage) }
    }

    // MARK: Discarding

    /// Reverts the selected lines of an unstaged or untracked file once the user confirmed it; the index stays as it is.
    package func discard(lines: [Int: IndexSet], of file: FileDiff, in source: DiffSource) {
        if source == .untracked, file.hunks.count == 1, let hunk = file.hunks.first, let selected = lines[0], hunk.lines.indices.allSatisfy(selected.contains) {
            discard(tracked: [], untracked: [file.path])
            return
        }
        discard(.lines(path: file.path), "git apply -R \(file.path) \(lines)") { try await $0.apply(lines: lines, of: file, in: source, .discard) }
    }

    /// Discarding the entire contents of a new file uses the file list's Trash action.
    package func discard(_ hunk: DiffHunk, of file: FileDiff, untracked: Bool) {
        if untracked {
            discard(tracked: [], untracked: [file.path])
        } else {
            discard(.hunk(path: file.path), "git apply -R \(file.path) \(hunk.header)") { try await $0.apply(hunk, of: file, .discard) }
        }
    }

    /// Reverts tracked files to their staged content and moves untracked ones to the Trash, once the user confirmed it; staged changes stay. Other files are left out.
    package func discard(_ files: [FileSelection], completion: @escaping @MainActor (UseCaseOutcome) -> Void = { _ in }) {
        let tracked = files.filter { $0.source == .unstaged }.map(\.path)
        let untracked = files.filter { $0.source == .untracked }.map(\.path)
        discard(tracked: tracked, untracked: untracked, completion: completion)
    }

    private func discard(tracked: [String], untracked: [String], completion: @escaping @MainActor (UseCaseOutcome) -> Void = { _ in }) {
        guard !tracked.isEmpty || !untracked.isEmpty else { return finish(.declined, completion) }
        let root = URL(fileURLWithPath: context.worktree.path.string)
        let trash = untracked.map { root.appendingPathComponent($0) }
        discard(.files(tracked: tracked, untracked: untracked), "git restore \(tracked) \(untracked)", completion: completion) { worktree in
            try await worktree.discardUnstagedChanges(tracked)
            try trash.forEach { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        }
    }

    private func discard(_ target: DiscardTarget, _ name: String, completion: @escaping @MainActor (UseCaseOutcome) -> Void = { _ in }, _ operation: @escaping @Sendable (Worktree) async throws -> Void) {
        Task {
            guard await delegate?.stagingShouldDiscard(target) == true else { return finish(.declined, completion) }
            run(name, .discard, completion: completion, operation)
        }
    }

    // MARK: Running

    func finish(_ outcome: UseCaseOutcome, _ completion: @MainActor (UseCaseOutcome) -> Void = { _ in }) {
        delegate?.useCaseDidFinish(outcome)
        completion(outcome)
    }

    /// `name` tells this write from the others waiting: the queue drops a write whose name is already waiting, which is right for a repeated request and wrong for the next file or hunk.
    private func run(_ name: String, _ kind: Operation = .changeIndex, completion: @escaping @MainActor (UseCaseOutcome) -> Void = { _ in }, _ operation: @escaping @Sendable (Worktree) async throws -> Void) {
        let worktree = context.worktree
        let context = context
        Task {
            var outcome = UseCaseOutcome.succeeded
            do {
                try await context.write(operation: name) { try await operation(worktree) }
            } catch {
                self.delegate?.stagingDidFail(kind, .failed(error, retryStashed: nil))
                outcome = .failed
            }
            await self.context.refresh()
            self.onChange?()
            self.finish(outcome, completion)
        }
    }
}
