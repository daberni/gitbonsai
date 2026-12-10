import Foundation

/// The one GraphQL request that asks a GitHub repository for the pull requests of many branches at once: an aliased `pullRequests(headRefName:)` field per branch.
enum GitHubPullRequestQuery {
    /// Branches per request; GitHub limits a query's node count, and five pull requests per branch keep this well below it.
    static let branchesPerRequest = 50

    /// The request body for `branches` of `repository`. Names travel as variables, so no branch name needs GraphQL escaping.
    static func body(owner: String, name: String, branches: [String]) -> Data {
        let fields = branches.indices.map { "b\($0): pullRequests(headRefName: $b\($0), first: 5, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { ...pr } }" }
        let declarations = ["$owner: String!", "$name: String!"] + branches.indices.map { "$b\($0): String!" }
        let query = """
        query(\(declarations.joined(separator: ", "))) {
          repository(owner: $owner, name: $name) {
            \(fields.joined(separator: "\n    "))
          }
        }
        fragment pr on PullRequest {
          number title url state isDraft mergeable updatedAt headRefName
          headRepositoryOwner { login }
          commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
        }
        """
        var variables: [String: String] = ["owner": owner, "name": name]
        for (index, branch) in branches.enumerated() { variables["b\(index)"] = branch }
        return try! JSONSerialization.data(withJSONObject: ["query": query, "variables": variables], options: [.sortedKeys])
    }

    /// Every pull request in a response, in the order GitHub listed them per branch.
    /// A pull request whose head repository is gone (a deleted fork) has no owner and is left out: no branch here can be its head.
    static func parse(_ data: Data) throws -> [PullRequest] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw HostingError.unexpected("not JSON") }
        if let errors = object["errors"] as? [[String: Any]], !errors.isEmpty {
            let types = errors.compactMap { $0["type"] as? String }
            if types.contains("NOT_FOUND") { throw HostingError.notFound }
            if types.contains("RATE_LIMITED") { throw HostingError.rateLimited }
            if (object["data"] as? [String: Any])?["repository"] == nil { throw HostingError.unexpected(types.first ?? "error") }
        }
        guard let repository = (object["data"] as? [String: Any])?["repository"] as? [String: Any] else { throw HostingError.notFound }
        let fields = repository.keys.compactMap { key in Int(key.dropFirst()).map { ($0, key) } }.sorted { $0.0 < $1.0 }
        return fields.flatMap { _, key -> [PullRequest] in
            let nodes = (repository[key] as? [String: Any])?["nodes"] as? [[String: Any]] ?? []
            return nodes.compactMap(pullRequest)
        }
    }

    private static func pullRequest(_ node: [String: Any]) -> PullRequest? {
        guard let number = node["number"] as? Int, let title = node["title"] as? String, let url = (node["url"] as? String).flatMap(URL.init(string:)), let branch = node["headRefName"] as? String, let owner = (node["headRepositoryOwner"] as? [String: Any])?["login"] as? String else { return nil }
        let commit = ((node["commits"] as? [String: Any])?["nodes"] as? [[String: Any]])?.last?["commit"] as? [String: Any]
        let checks = (commit?["statusCheckRollup"] as? [String: Any])?["state"] as? String
        let state = state(of: node["state"] as? String, isDraft: node["isDraft"] as? Bool ?? false, mergeable: node["mergeable"] as? String, checks: checks)
        let updated = (node["updatedAt"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
        return PullRequest(number: number, title: title, url: url, state: state, head: PullRequest.Head(owner: owner, branch: branch), updatedAt: updated)
    }

    /// An open pull request shows what holds it up first: still a draft, then conflicts, then failing and running checks.
    static func state(of state: String?, isDraft: Bool, mergeable: String?, checks: String?) -> PullRequest.State {
        switch state {
        case "MERGED": return .merged
        case "CLOSED": return .closed
        default: break
        }
        if isDraft { return .draft }
        if mergeable == "CONFLICTING" { return .conflicts }
        switch checks {
        case "FAILURE", "ERROR": return .checksFailed
        case "PENDING", "EXPECTED": return .checksPending
        default: return .open
        }
    }
}
