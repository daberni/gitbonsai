import Foundation

extension Repository {
    /// The tags `remote` has, from `git ls-remote --tags`, keyed by name.
    /// git cannot prompt (`GIT_TERMINAL_PROMPT=0`); a remote that does not answer within `timeout` fails with `GitError.kind == .timedOut`, so a caller never waits on the network.
    public func remoteTags(on remote: Remote, timeout: Duration = .seconds(10)) async throws -> [Ref: RemoteTag] {
        let arguments = ["ls-remote", "--tags", remote.name]
        let output = try await Self.withTimeout(timeout, arguments: arguments) { [runner] in try await runner.run(arguments).stdout }
        return Self.parseRemoteTags(output)
    }


    /// `<object>\trefs/tags/<name>` per tag, followed by `<commit>\trefs/tags/<name>^{}` for an annotated one.
    static func parseRemoteTags(_ data: Data) -> [Ref: RemoteTag] {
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

    /// Returns as soon as the operation finishes, the time is up or the caller is cancelled; the last two cancel git. A git that does not stop on cancellation, an ssh still holding its pipes for instance, is left to finish on its own.
    static func withTimeout<T: Sendable>(_ timeout: Duration, arguments: [String], _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let work = Task { try await operation() }
        let gate = ResumeOnce<T>()
        let timer = Task {
            try await Task.sleep(for: timeout)
            work.cancel()
            gate.resume(with: .failure(GitError(arguments: arguments, exitCode: GitError.timeoutExitCode, stderr: "no answer within \(timeout)")))
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.set(continuation)
                Task {
                    let result = await work.result
                    timer.cancel()
                    gate.resume(with: result)
                }
            }
        } onCancel: {
            work.cancel()
            timer.cancel()
            gate.resume(with: .failure(CancellationError()))
        }
    }
}
/// Resumes a continuation once, whichever of several racing tasks gets there first. A result that arrives before the continuation is set, a cancellation before the wait began for instance, is kept for it.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var early: Result<T, Error>?
    private var done = false

    func set(_ continuation: CheckedContinuation<T, Error>) {
        let result: Result<T, Error>? = lock.withLock {
            if let early { return early }
            self.continuation = continuation
            return nil
        }
        if let result { continuation.resume(with: result) }
    }

    func resume(with result: Result<T, Error>) {
        let pending: CheckedContinuation<T, Error>? = lock.withLock {
            guard !done else { return nil }
            done = true
            guard let continuation else {
                early = result
                return nil
            }
            self.continuation = nil
            return continuation
        }
        pending?.resume(with: result)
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
