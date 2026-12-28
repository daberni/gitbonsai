import Foundation

/// A repository an account can see on its service, as a clone source.
public struct RemoteRepository: Hashable, Sendable {
    public let owner: String
    public let name: String
    /// The HTTPS clone URL; it works with the credential helper without an SSH key.
    public let cloneURL: String
    public let sshURL: String
    public let isPrivate: Bool
    public let summary: String?

    public init(owner: String, name: String, cloneURL: String, sshURL: String, isPrivate: Bool, summary: String?) {
        self.owner = owner
        self.name = name
        self.cloneURL = cloneURL
        self.sshURL = sshURL
        self.isPrivate = isPrivate
        self.summary = summary
    }

    public var fullName: String { "\(owner)/\(name)" }
}

/// `GET /user/repos`: the repositories the token's account owns, collaborates on or sees through its organisations, newest push first, page by page.
enum GitHubRepositoryListing {
    private static let perPage = 100
    /// Enough pages for a large account without letting a huge one run on.
    static let maximumPages = 10

    static func firstPage() -> URL {
        URL(string: "https://api.github.com/user/repos?per_page=\(perPage)&sort=pushed&affiliation=owner,collaborator,organization_member")!
    }

    static func parse(_ data: Data) throws -> [RemoteRepository] {
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw HostingError.unexpected("repositories") }
        return items.compactMap { item in
            guard let name = item["name"] as? String, let owner = (item["owner"] as? [String: Any])?["login"] as? String, let cloneURL = item["clone_url"] as? String, let sshURL = item["ssh_url"] as? String else { return nil }
            return RemoteRepository(owner: owner, name: name, cloneURL: cloneURL, sshURL: sshURL, isPrivate: item["private"] as? Bool ?? false, summary: item["description"] as? String)
        }
    }

    /// The `rel="next"` target of a `Link` header, which GitHub sends while more pages follow.
    static func nextPage(_ link: String?) -> URL? {
        guard let link else { return nil }
        for part in link.split(separator: ",") where part.contains(#"rel="next""#) {
            guard let open = part.firstIndex(of: "<"), let close = part.firstIndex(of: ">"), open < close else { continue }
            return URL(string: String(part[part.index(after: open)..<close]))
        }
        return nil
    }
}

extension RemoteRepository {
    /// The repositories whose name or owner contains `query`, names that start with it first, then names that contain it, then owners; the service's order within each.
    public static func search(_ repositories: [RemoteRepository], for query: String, limit: Int) -> [RemoteRepository] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return Array(repositories.prefix(limit)) }
        func rank(_ repository: RemoteRepository) -> Int? {
            if repository.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil { return 0 }
            if repository.name.localizedStandardContains(query) { return 1 }
            if repository.fullName.localizedStandardContains(query) { return 2 }
            return nil
        }
        let ranked = repositories.enumerated().compactMap { offset, repository in rank(repository).map { (rank: $0, offset: offset, repository: repository) } }
        return ranked.sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }.prefix(limit).map(\.repository)
    }
}
