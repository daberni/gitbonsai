import GitEngine

/// Where the two versions in a conflict came from.
package struct ConflictSides {
    package enum Source {
        case ref(Ref)
        case commit(ObjectName)
        case abbreviatedCommit(String)
        case stash
        case revision(String)
    }

    package let ourSource: Source
    package let theirSource: Source

    package init(ours: Source, theirs: Source) {
        ourSource = ours
        theirSource = theirs
    }

    /// A rebase replays commits onto what HEAD has become. A merge, cherry-pick or revert applies into the current branch.
    package static func of(_ progress: OperationProgress?, branch: Ref?, head: ObjectName?, refAt: (ObjectName) -> Ref?) -> ConflictSides {
        func namedCommit(_ id: ObjectName) -> Source { refAt(id).map(Source.ref) ?? .commit(id) }
        let current = branch.map(Source.ref) ?? head.map(namedCommit) ?? .revision("HEAD")
        guard let progress else { return ConflictSides(ours: current, theirs: .stash) }
        switch progress.kind {
        case .merge:
            return ConflictSides(ours: current, theirs: progress.commit.map(namedCommit) ?? .revision("MERGE_HEAD"))
        case .cherryPick, .revert:
            return ConflictSides(ours: current, theirs: progress.commit.map(Source.commit) ?? .revision(progress.kind.command))
        case .rebase:
            let replayed: Source
            if case .conflict(let commit, _)? = progress.stop {
                replayed = .abbreviatedCommit(commit)
            } else {
                replayed = progress.commit.map(Source.commit) ?? .revision("REBASE_HEAD")
            }
            return ConflictSides(ours: head.map(namedCommit) ?? current, theirs: replayed)
        }
    }
}
