import GitEngine

@MainActor
package final class ConflictStatus {
    private let state: RepositoryState
    /// The conflicts whose sides git takes for binary, read again with every status that has conflicts.
    package private(set) var binary: Set<String> = []
    package private(set) var mergeTool: String?
    private var generation = 0

    /// The files with an open conflict, as the last status read them.
    package var openConflicts: [String] { state.status?.conflicted.map(\.path) ?? [] }

    /// For opposite modify/delete conflicts, taking a side keeps only its files. Keep File keeps all of them.
    package func wholeFileChoices(for paths: [String]) -> (take: [ConflictSide], keep: Bool) {
        let selected = Set(paths)
        var remainingSides: Set<ConflictSide> = []
        var hasBothDeleted = false
        for entry in state.status?.entries ?? [] where selected.contains(entry.path) {
            switch entry.conflict {
            case .bothModified, .bothAdded: return ([.theirs, .ours], false)
            case .deletedByUs, .addedByThem: remainingSides.insert(.theirs)
            case .deletedByThem, .addedByUs: remainingSides.insert(.ours)
            case .bothDeleted: hasBothDeleted = true
            case nil: continue
            }
        }
        let canKeep = !remainingSides.isEmpty && !hasBothDeleted
        if canKeep, remainingSides.count == 1 { return ([], true) }
        return ([.theirs, .ours].filter(remainingSides.contains), canKeep)
    }

    package init(state: RepositoryState) {
        self.state = state
    }

    /// Reads which conflicts are binary and the merge tool's name; called whenever the status changed.
    package func update() {
        generation += 1
        let current = generation
        guard state.status?.hasConflicts == true else {
            binary = []
            return
        }
        let worktree = state.worktree
        Task {
            let binary = (try? await worktree.binaryConflictPaths()) ?? []
            let tool = await MergeTools.name(in: worktree)
            guard current == generation else { return }
            self.binary = binary
            mergeTool = tool
        }
    }
}
