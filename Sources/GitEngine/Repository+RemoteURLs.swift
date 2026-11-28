import Foundation

/// The repository's remotes in configuration order and the remote the current branch tracks.
public struct RemoteURLs: Sendable, Equatable {
    public struct Remote: Sendable, Equatable {
        public let name: RemoteName
        public let url: String

        public init(name: RemoteName, url: String) {
            self.name = name
            self.url = url
        }
    }

    public let remotes: [Remote]
    /// The remote of the branch asked about; nil without a branch or when it has no upstream.
    public let upstreamRemote: RemoteName?

    public init(remotes: [Remote], upstreamRemote: RemoteName?) {
        self.remotes = remotes
        self.upstreamRemote = upstreamRemote
    }
}

extension Repository {
    /// The remotes with their URLs, and the remote `branch` pulls from; a worktree's checked-out branch names which one matters.
    public func remoteURLs(upstreamOf branch: RefName? = nil) async throws -> RemoteURLs {
        // Exit code 1 means no remote is configured.
        let config = try await runner.run(["config", "-z", "--get-regexp", #"^remote\..*\.url$"#], accepting: [0, 1])
        let upstream: RemoteName? = if let branch { await configValue("branch.\(branch.shortName).remote").map { RemoteName($0) } } else { nil }
        return RemoteURLs(remotes: Self.parseRemoteURLs(config.stdout), upstreamRemote: upstream)
    }

    /// `remote.<name>.url\n<url>\0` per entry; a name may contain dots. A remote with several URLs keeps its first.
    static func parseRemoteURLs(_ data: Data) -> [RemoteURLs.Remote] {
        var remotes: [RemoteURLs.Remote] = []
        for record in data.split(separator: 0) {
            let text = String(decoding: record, as: UTF8.self)
            guard let newline = text.firstIndex(of: "\n") else { continue }
            let key = text[..<newline]
            guard key.hasPrefix("remote."), key.hasSuffix(".url") else { continue }
            let name = String(key.dropFirst("remote.".count).dropLast(".url".count))
            guard !name.isEmpty, !remotes.contains(where: { $0.name.rawValue == name }) else { continue }
            remotes.append(RemoteURLs.Remote(name: RemoteName(name), url: String(text[text.index(after: newline)...])))
        }
        return remotes
    }
}
