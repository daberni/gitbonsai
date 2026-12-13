import Foundation
import GitEngine

/// What the detail panel loads: the files of a commit or stash and the line counts of the working directory. It owns the load and its timing and reports what to show through `onEvent`; showing something new stops the load before, so a late answer never arrives. A commit's files are kept, as a commit never changes.
@MainActor
package final class DetailViewModel {
    /// The files of one commit, or of a stash by the areas it was taken from.
    package enum CommitFiles: Sendable {
        case commit([ChangedFile])
        case stash(StashChanges)

        package var all: [ChangedFile] {
            switch self {
            case .commit(let files): files
            case .stash(let changes): changes.staged + changes.unstaged + changes.untracked
            }
        }
    }

    /// Line counts of the working directory by path, unstaged and staged.
    package struct WorkingStats: Sendable {
        package var unstaged: [String: DiffStat] = [:]
        package var staged: [String: DiffStat] = [:]
    }

    package enum Event {
        /// The commit's files are still loading at the deadline: the panel says so in place of the old list.
        case commitFilesSlow(ObjectName)
        case commitFiles(Commit, CommitFiles)
        /// Counting takes longer than `countWait`: the file names show first, without counts.
        case workingNamesFirst
        case workingStats(WorkingStats)
    }

    /// How long a newly shown working directory waits for its line counts before its names show alone.
    static let countWait = Duration.milliseconds(150)

    package var onEvent: ((Event) -> Void)?

    /// The worktree the panel shows; another worktree gets new models.
    let worktree: Worktree
    private var task: Task<Void, Never>?
    /// A commit's files or the working directory's counts are still being read; tests wait for it before they look at the panel.
    package var isBusy: Bool { task != nil || branchesTask != nil }
    private var branchesTask: Task<Void, Never>?
    private var commitFiles: [CommitKey: CommitFiles] = [:]
    private var commitOrder: [CommitKey] = []
    private static let keptCommits = 64

    private struct CommitKey: Hashable {
        let id: ObjectName
        let isStash: Bool
    }

    package init(worktree: Worktree) {
        self.worktree = worktree
    }

    /// Where a commit's hosting remote is looked up for its author's avatar.
    package var repository: Repository { worktree.repository }

    /// Reads the branches that contain `commit` apart from its files, so neither the header nor the files wait for it. A new call or `cancelBranches()` drops the answer before; a failed read reports nothing.
    package func loadBranches(containing commit: ObjectName, completion: @escaping @MainActor ([Ref]) -> Void) {
        branchesTask?.cancel()
        let repository = repository
        branchesTask = Task { [weak self] in
            let branches = try? await repository.branches(containing: commit)
            guard !Task.isCancelled else { return }
            self?.branchesTask = nil
            if let branches { completion(branches) }
        }
    }

    package func cancelBranches() {
        branchesTask?.cancel()
        branchesTask = nil
    }

    /// Reports `.commitFiles` once git has answered, and `.commitFilesSlow` first when that is after `slowAfter`. A read that fails lists no files.
    package func showCommit(_ commit: Commit, isStash: Bool, slowAfter deadline: ContinuousClock.Instant) {
        cancel()
        let key = CommitKey(id: commit.id, isStash: isStash)
        if let cached = commitFiles[key] {
            onEvent?(.commitFiles(commit, cached))
            return
        }
        let repository = worktree.repository
        task = Task { [weak self] in
            let note = Task { [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.onEvent?(.commitFilesSlow(commit.id))
            }
            let read = await withTaskCancellationHandler { await Self.files(of: commit, isStash: isStash, in: repository) } onCancel: { note.cancel() }
            note.cancel()
            guard let self, !Task.isCancelled else { return }
            task = nil
            if let read { remember(read, for: key) }
            onEvent?(.commitFiles(commit, read ?? (isStash ? .stash(StashChanges(staged: [], unstaged: [], untracked: [], untrackedCommit: nil)) : .commit([]))))
        }
    }

    /// Reports `.workingStats` once counted; a new list (not an update of the shown one) gets `.workingNamesFirst` when counting takes longer than `countWait`. Counts that cannot be read are left out.
    package func showWorkingDirectory(untracked: [String], isUpdate: Bool) {
        cancel()
        let worktree = worktree
        task = Task { [weak self] in
            let namesFirst: Task<Void, Never>? = isUpdate ? nil : Task { [weak self] in
                try? await Task.sleep(for: Self.countWait)
                guard !Task.isCancelled else { return }
                self?.onEvent?(.workingNamesFirst)
            }
            let stats = await withTaskCancellationHandler { await Self.workingStats(of: worktree, untracked: untracked) } onCancel: { namesFirst?.cancel() }
            namesFirst?.cancel()
            guard let self, !Task.isCancelled else { return }
            task = nil
            onEvent?(.workingStats(stats))
        }
    }

    /// The panel shows something else: the running load stops and reports nothing more.
    package func cancel() {
        task?.cancel()
        task = nil
    }

    private nonisolated static func files(of commit: Commit, isStash: Bool, in repository: Repository) async -> CommitFiles? {
        if isStash {
            guard let changes = try? await repository.stashChanges(of: commit) else { return nil }
            return .stash(changes)
        }
        guard let files = try? await repository.changedFiles(of: commit) else { return nil }
        return .commit(files)
    }

    private nonisolated static func workingStats(of worktree: Worktree, untracked: [String]) async -> WorkingStats {
        async let unstaged = worktree.workingStats(staged: false)
        async let staged = worktree.workingStats(staged: true)
        let untrackedStats = worktree.untrackedStats(untracked)
        let unstagedStats = ((try? await unstaged) ?? [:]).merging(untrackedStats) { tracked, _ in tracked }
        return WorkingStats(unstaged: unstagedStats, staged: (try? await staged) ?? [:])
    }

    private func remember(_ files: CommitFiles, for key: CommitKey) {
        if commitFiles.updateValue(files, forKey: key) == nil { commitOrder.append(key) }
        while commitOrder.count > Self.keptCommits { commitFiles[commitOrder.removeFirst()] = nil }
    }
}
