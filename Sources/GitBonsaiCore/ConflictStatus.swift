import GitEngine

@MainActor
package final class ConflictStatus {
    private let state: RepositoryState
    /// The open conflicts git merges as binary, read again with every status that has conflicts.
    package private(set) var binary: Set<String> = []
    package private(set) var mergeTool: String?
    private var generation = 0

    /// The unmerged files as the last status read them: with an open conflict, or resolved in the working tree and still to be staged.
    package var openConflicts: [String] { state.status?.openConflicts.map(\.path) ?? [] }
    package var resolvedConflicts: [String] { state.status?.resolvedConflicts.map(\.path) ?? [] }
    /// All of them, the open ones first.
    package var files: [String] { openConflicts + resolvedConflicts }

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
        let open = openConflicts
        Task {
            let binary = (try? await worktree.binaryConflictPaths(among: open)) ?? []
            let tool = await MergeTools.name(in: worktree)
            guard current == generation else { return }
            self.binary = binary
            mergeTool = tool
        }
    }
}
