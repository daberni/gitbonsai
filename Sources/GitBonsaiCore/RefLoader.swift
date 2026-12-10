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

    /// The remotes whose URL FETCH_HEAD names, in lines such as `<sha>\tnot-for-merge\tbranch 'main' of <url>`. A fetch of all remotes lists each of them; one of a single remote replaces the file, so the others keep the time the tab knows.
    static func remotesInFetchHead(of repository: Repository, among remotes: [Remote]) -> [Remote] {
        guard let data = FileManager.default.contents(atPath: repository.commonDirectory.appending("FETCH_HEAD").string) else { return [] }
        let urls = Set(String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            line.range(of: " of ", options: .backwards).map { fetchHeadForm(String(line[$0.upperBound...])) }
        })
        return remotes.filter { remote in remote.url.map { urls.contains(fetchHeadForm($0)) } ?? false }
    }

    /// FETCH_HEAD writes a URL without trailing slashes, without `.git` and without the user's credentials; the configured URL is compared in the same form.
    private static func fetchHeadForm(_ url: String) -> String {
        var url = url
        if let scheme = url.range(of: "://"), let at = url[scheme.upperBound...].firstIndex(of: "@"), !url[scheme.upperBound..<at].contains("/") {
            url.removeSubrange(scheme.upperBound...at)
        }
        while url.hasSuffix("/") { url.removeLast() }
        if url.hasSuffix(".git") { url.removeLast(4) }
        while url.hasSuffix("/") { url.removeLast() }
        return url
    }
}
