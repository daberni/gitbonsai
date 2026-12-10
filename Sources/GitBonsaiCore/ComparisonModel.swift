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
        package let changed: [ChangedFile]
        package let source: DiffSource
    }

    package func comparison(of commits: [Commit]) async -> CommitComparison {
        await repository.comparison(of: commits)
    }

    package func files(against base: ObjectName) async -> [Files]? {
        guard let comparison = try? await worktree.workingTreeComparison(with: base) else { return nil }
        let source = DiffSource.workingTree(base: base)
        var groups = [Files(group: .files, changed: comparison.tracked, source: source)]
        if !comparison.untracked.isEmpty { groups.append(Files(group: .untracked, changed: comparison.untracked, source: source)) }
        return groups
    }

    package func files(in comparison: CommitComparison, sinceMergeBase: Bool) async -> [Files]? {
        switch comparison {
        case .pair(let older, let newer, let base):
            let from = sinceMergeBase ? base ?? older.id : older.id
            let files = (try? await repository.changedFiles(from: from, to: newer.id)) ?? []
            return [Files(group: .files, changed: files, source: .revisions(base: from, target: newer.id))]
        case .run(let commits):
            guard let newest = commits.first, let oldest = commits.last, let base = try? await repository.base(before: oldest) else { return nil }
            let files = (try? await repository.changedFiles(from: base, to: newest.id)) ?? []
            return [Files(group: .files, changed: files, source: .revisions(base: base, target: newest.id))]
        case .separate(let commits):
            return await withTaskGroup(of: (Int, [ChangedFile]).self) { group in
                for (index, commit) in commits.enumerated() {
                    group.addTask { (index, (try? await repository.changedFiles(of: commit)) ?? []) }
                }
                var perCommit = [[ChangedFile]](repeating: [], count: commits.count)
                for await (index, files) in group { perCommit[index] = files }
                return zip(commits, perCommit).map { Files(group: .commit($0), changed: $1, source: .commit($0)) }
            }
        }
    }
}
