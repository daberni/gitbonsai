import GitEngine

/// Loads the grouped changes and their diff sources for a commit selection.
package struct ComparisonModel: Sendable {
    private let worktree: Worktree
    private var repository: Repository { worktree.repository }

    package init(worktree: Worktree) {
        self.worktree = worktree
    }

    package struct Files: Sendable {
        package enum Group: Sendable {
            case files
            case untracked
            case commit(Commit)
        }

        package let group: Group
        /// Fails only for one of several separate commits; the others still show their files.
        package let changed: Result<[ChangedFile], any Error>
        package let source: DiffSource
    }

    package func comparison(of commits: [Commit]) async -> CommitComparison {
        await repository.comparison(of: commits)
    }

    package func files(against base: ObjectName) async throws -> [Files] {
        let comparison = try await worktree.workingTreeComparison(with: base)
        let source = DiffSource.workingTree(base: base)
        var groups = [Files(group: .files, changed: .success(comparison.tracked), source: source)]
        if !comparison.untracked.isEmpty { groups.append(Files(group: .untracked, changed: .success(comparison.untracked), source: source)) }
        return groups
    }

    package func files(in comparison: CommitComparison, sinceMergeBase: Bool) async throws -> [Files] {
        switch comparison {
        case .pair(let older, let newer, let base):
            let from = sinceMergeBase ? base ?? older.id : older.id
            let files = try await repository.changedFiles(from: from, to: newer.id)
            return [Files(group: .files, changed: .success(files), source: .revisions(base: from, target: newer.id))]
        case .run(let commits):
            let newest = commits[0]
            let base = try await repository.base(before: commits[commits.count - 1])
            let files = try await repository.changedFiles(from: base, to: newest.id)
            return [Files(group: .files, changed: .success(files), source: .revisions(base: base, target: newest.id))]
        case .separate(let commits):
            let changed = await withTaskGroup(of: (ObjectName, Result<[ChangedFile], any Error>).self) { group in
                for commit in commits {
                    // `Result` instead of a `do`/`catch` that returns from both branches: Swift 6.4.4 loses the group's answers with that in optimized builds.
                    group.addTask { (commit.id, await Result { try await repository.changedFiles(of: commit) }) }
                }
                return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
            }
            return commits.compactMap { commit in
                changed[commit.id].map { Files(group: .commit(commit), changed: $0, source: .commit(commit)) }
            }
        }
    }
}
