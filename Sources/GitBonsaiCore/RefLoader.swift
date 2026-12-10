import Foundation
import GitEngine

/// Reads stashes and the time of the last fetch, keyed the way the history looks them up.
enum RefLoader {
    static func stashes(of repository: Repository) async -> [StashEntry]? {
        try? await repository.stashEntries()
    }

    /// The first stash on each commit, as the history and the log's starting points look them up.
    static func byCommit(_ stashes: [StashEntry]) -> [ObjectName: StashEntry] {
        Dictionary(stashes.map { ($0.commitID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The modification date of FETCH_HEAD is the time of the last fetch; git offers no command for it.
    /// Nil when the repository was never fetched.
    static func lastFetch(of repository: Repository) -> Date? {
        let directory = repository.commonDirectory
        let attributes = try? FileManager.default.attributesOfItem(atPath: directory.appending("FETCH_HEAD").string)
        return attributes?[.modificationDate] as? Date
    }
}
