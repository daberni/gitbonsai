import Foundation

/// The host and path of a remote URL in any form git accepts: `https://host/owner/name.git`, `ssh://git@host:22/owner/name` or `git@host:owner/name.git`.
public enum RemoteAddress {
    /// The lower-cased host and the path without leading slash, trailing slash or `.git`; nil for local paths.
    public static func hostAndPath(of remoteURL: String) -> (host: String, path: String)? {
        let text = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var host: String
        var path: String
        if text.contains("://") {
            guard let components = URLComponents(string: text), let parsedHost = components.host, !parsedHost.isEmpty else { return nil }
            host = parsedHost
            path = components.path
        } else {
            // scp-like `[user@]host:path`; a slash before the colon makes it a local path.
            guard let colon = text.firstIndex(of: ":"), !text[..<colon].contains("/") else { return nil }
            host = String(text[..<colon])
            if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
            path = String(text[text.index(after: colon)...])
            guard !host.isEmpty else { return nil }
        }
        path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix(".git") { path.removeLast(4) }
        return (host.lowercased(), path)
    }
}

/// A repository on a hosting service, as a remote URL names it.
public struct HostedRepository: Hashable, Sendable, CustomStringConvertible {
    public let host: HostingService
    public let owner: String
    public let name: String

    public init(host: HostingService, owner: String, name: String) {
        self.host = host
        self.owner = owner
        self.name = name
    }

    /// The repository behind a remote URL on a supported service; nil for other hosts and local paths.
    public init?(remoteURL: String) {
        guard let (hostName, path) = RemoteAddress.hostAndPath(of: remoteURL), let service = HostingService(host: hostName) else { return nil }
        let parts = path.split(separator: "/")
        guard parts.count == 2 else { return nil }
        self.init(host: service, owner: String(parts[0]), name: String(parts[1]))
    }

    public var description: String { "\(owner)/\(name)" }

    // MARK: Web pages

    /// The repository's page on the service.
    private var webURL: URL {
        URL(string: "https://\(host.host)/\(Self.encoded(owner))/\(Self.encoded(name))")!
    }

    /// The page of one commit.
    public func commitURL(_ sha: String) -> URL {
        URL(string: webURL.absoluteString + "/" + host.commitPath + "/" + Self.encoded(sha))!
    }

    /// The page of a branch on the service, by its name there; slashes stay path separators, everything else outside a URL path is percent-encoded.
    public func branchURL(_ branch: String) -> URL {
        URL(string: webURL.absoluteString + "/" + host.branchPath + "/" + Self.encoded(branch))!
    }

    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? text
    }

    private static let pathAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "%;?#"))
}

/// A hosting service the app signs in to. GitHub for now; GitLab and Bitbucket join on the same account model.
public enum HostingService: String, Hashable, Sendable, Codable, CaseIterable {
    case gitHub = "github.com"

    private static let gitHubHosts: Set<String> = ["github.com", "www.github.com", "ssh.github.com"]

    public init?(host: String) {
        guard Self.gitHubHosts.contains(host.lowercased()) else { return nil }
        self = .gitHub
    }

    /// The host name as accounts are stored under it.
    public var host: String { rawValue }

    /// The service's name as menus show it.
    public var displayName: String {
        switch self {
        case .gitHub: "GitHub"
        }
    }

    /// The path segment before a commit's SHA in its web page.
    fileprivate var commitPath: String {
        switch self {
        case .gitHub: "commit"
        }
    }

    /// The path segment before a branch name in its web page.
    fileprivate var branchPath: String {
        switch self {
        case .gitHub: "tree"
        }
    }
}
