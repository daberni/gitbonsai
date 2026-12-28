import Foundation

extension Repository {
    /// The tags `remote` has, from `git ls-remote --tags`, keyed by name.
    /// git cannot prompt (`GIT_TERMINAL_PROMPT=0`); a remote that does not answer within `timeout` fails with `GitError.kind == .timedOut`, so a caller never waits on the network.
    public func remoteTags(on remote: Remote, timeout: Duration = .seconds(10)) async throws -> [Ref: RemoteTag] {
        let arguments = ["ls-remote", "--tags", remote.name]
        let output = try await withThrowingTaskGroup(of: Data.self) { [runner] group in
            group.addTask { try await runner.run(arguments).stdout }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw GitError(arguments: arguments, exitCode: GitError.timeoutExitCode, stderr: "no answer within \(timeout)")
            }
            // The first to end decides; the group cancels the other and waits for it, which `ProcessExecution` bounds for a git that does not stop.
            defer { group.cancelAll() }
            return try await group.next()!
        }
        return Self.parseRemoteTags(output)
    }

    /// `<object>\trefs/tags/<name>` per tag, followed by `<commit>\trefs/tags/<name>^{}` for an annotated one.
    private static func parseRemoteTags(_ data: Data) -> [Ref: RemoteTag] {
        var objects: [String: String] = [:]
        var peeled: [String: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, parts[1].hasPrefix("refs/tags/") else { continue }
            let id = String(parts[0])
            let name = parts[1].dropFirst("refs/tags/".count)
            if name.hasSuffix("^{}") {
                peeled[String(name.dropLast(3))] = id
            } else {
                objects[String(name)] = id
            }
        }
        return objects.reduce(into: [:]) { targets, entry in
            targets[.tag(entry.key)] = RemoteTag(object: ObjectName(entry.value), commit: ObjectName(peeled[entry.key] ?? entry.value))
        }
    }

    /// How one tag name compares with one remote, nil when neither side has it as a tag. Tags are the same when their refs name the same object; for annotated tags that is the tag object, so a tag recreated on the same commit still differs.
    /// `otherLocal` is the object of a local tag of a tree or a blob: the remote may have it too, and it is no tag only the remote has.
    public static func compareTag(local: Tag?, otherLocal: ObjectName?, remote: RemoteTag?) -> TagSyncState? {
        if let local {
            guard let remote else { return .localOnly }
            return remote.object == local.object ? .same : .differs(local: local, remote: remote)
        }
        if let otherLocal { return remote?.object == otherLocal ? .same : nil }
        return remote.map(TagSyncState.remoteOnly)
    }

    /// `compareTag` for every tag name either side has.
    public static func compareTags(local: [Tag], otherLocal: [Ref: ObjectName], remote: [Ref: RemoteTag]) -> [Ref: TagSyncState] {
        let localByName = Dictionary(local.map { ($0.ref, $0) }) { first, _ in first }
        var states: [Ref: TagSyncState] = [:]
        for name in Set(localByName.keys).union(otherLocal.keys).union(remote.keys) {
            states[name] = compareTag(local: localByName[name], otherLocal: otherLocal[name], remote: remote[name])
        }
        return states
    }
}

/// A tag as a remote reports it with `git ls-remote --tags`: the object its ref names and the object behind it, which is the same for a lightweight tag.
public struct RemoteTag: Sendable, Hashable {
    public let object: ObjectName
    /// The tagged object, peeled through an annotated tag; usually a commit.
    public let commit: ObjectName

    public init(object: ObjectName, commit: ObjectName) {
        self.object = object
        self.commit = commit
    }

    public var isAnnotated: Bool { object != commit }
}

/// How one tag name compares between this repository and one remote.
public enum TagSyncState: Sendable, Hashable {
    /// Both point at the same object.
    case same
    case localOnly
    /// Same name, other object: a moved tag, or one recreated as annotated or lightweight. A push without force is rejected.
    case differs(local: Tag, remote: RemoteTag)
    /// Not fetched yet, or deleted here.
    case remoteOnly(RemoteTag)
}
