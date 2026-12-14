import Foundation
import System

/// What `git clone` is asked to do besides copying the default branch.
public struct CloneOptions: Sendable, Equatable {
    public var recurseSubmodules = false
    /// Only the newest commit (`--depth 1`).
    public var shallow = false
    /// The branch to check out instead of the remote's default; nil or empty takes the default.
    public var branch: String?

    public init(recurseSubmodules: Bool = false, shallow: Bool = false, branch: String? = nil) {
        self.recurseSubmodules = recurseSubmodules
        self.shallow = shallow
        self.branch = branch
    }

    /// The options as `git clone` arguments.
    public var arguments: [String] {
        var arguments: [String] = []
        if recurseSubmodules { arguments.append("--recurse-submodules") }
        if shallow { arguments += ["--depth", "1"] }
        if let branch, !branch.isEmpty { arguments += ["--branch", branch] }
        return arguments
    }
}

/// Recognizes what a user may paste as the source of a clone and the folder name git would give it.
public enum CloneSource {
    /// URLs git can clone (`https://`, `ssh://`, `git://`, `file://`, `user@host:path`) and absolute or `~` paths of existing folders.
    public static func isCloneable(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { return false }
        let schemes = ["https://", "http://", "ssh://", "git://", "file://", "git+ssh://", "ssh+git://"]
        if schemes.contains(where: { value.lowercased().hasPrefix($0) }) { return repositoryName(of: value) != nil }
        if value.hasPrefix("/") || value.hasPrefix("~/") {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: (value as NSString).expandingTildeInPath, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        return isScpLike(value)
    }

    /// The last path component without `.git`, like git's own default folder name; nil when the source names no path.
    public static func repositoryName(of source: String) -> String? {
        var value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        if value.hasSuffix(".git") { value.removeLast(4) }
        while value.hasSuffix("/") { value.removeLast() }
        let afterHost: Substring
        if let scheme = value.range(of: "://") {
            let rest = value[scheme.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            afterHost = rest[slash...]
        } else if isScpLike(value), let colon = value.firstIndex(of: ":") {
            afterHost = value[value.index(after: colon)...]
        } else {
            afterHost = Substring(value)
        }
        let name = afterHost.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
        return name.isEmpty ? nil : name
    }

    /// `git@github.com:owner/repo.git`: a host before the first colon and no slash before it.
    private static func isScpLike(_ value: String) -> Bool {
        guard let colon = value.firstIndex(of: ":"), colon != value.startIndex else { return false }
        let host = value[..<colon]
        return !host.contains("/") && value.index(after: colon) < value.endIndex
    }
}

extension Repository {
    /// Clones `url` into `destination`, which must not exist or be an empty folder, and reports git's progress as it arrives.
    /// Cancelling the task stops git and removes what it had written, so no half-cloned folder stays behind.
    public static func clone(
        url: String,
        to destination: FilePath,
        options: CloneOptions = CloneOptions(),
        gitPath: FilePath = GitRunner.defaultGitPath(),
        progress: @escaping @Sendable (TransferProgress) -> Void = { _ in }
    ) async throws {
        let target = URL(fileURLWithPath: destination.string).standardizedFileURL
        let found = FolderDestination.at(FilePath(target.path))
        let existedBefore = found != .missing
        // git refuses a folder with content; that content is the user's and must survive the failure.
        let ownsContent = found.acceptsNewContent
        let arguments = ["clone", "--progress"] + options.arguments + ["--", url, target.path]
        let reader = ProgressReader(progress)
        do {
            _ = try await GitRunner(repositoryPath: FilePath(NSTemporaryDirectory()), gitPath: gitPath).runCreating(arguments) { reader.append($0) }
            try Task.checkCancellation()
        } catch {
            if ownsContent { removeLeftovers(at: target, existedBefore: existedBefore) }
            throw error
        }
    }

    /// A folder git created goes; a folder that was there and empty before keeps existing but is emptied again.
    private static func removeLeftovers(at target: URL, existedBefore: Bool) {
        let manager = FileManager.default
        if !existedBefore {
            try? manager.removeItem(at: target)
            return
        }
        for item in (try? manager.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)) ?? [] {
            try? manager.removeItem(at: item)
        }
    }
}
