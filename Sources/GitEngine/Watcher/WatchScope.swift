import Foundation
import System

/// Decides which file events matter to a tab: the files of its working tree, its own git directory (HEAD, index, a rebase or merge in progress)
/// and what the repository's worktrees share (refs, packed refs, the stash, FETCH_HEAD, config, other worktrees' HEADs).
///
/// Object writes, lock files and reflogs other than the stash are noise. Which working tree files git ignores is for the watcher's owner to ask, once per burst.
public struct WatchScope: Sendable, Equatable {
    /// Real paths.
    public let root: FilePath
    public let gitDirectory: FilePath
    public let commonDirectory: FilePath
    /// Files of a worktree's own git directory that change what the tab shows.
    private static let ownFiles: Set<String> = ["HEAD", "index", "ORIG_HEAD", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD"]
    private static let ownFolders: Set<String> = ["rebase-merge", "rebase-apply"]
    private static let sharedFiles: Set<String> = ["packed-refs", "FETCH_HEAD", "config"]

    public init(root: FilePath, gitDirectory: FilePath, commonDirectory: FilePath) {
        self.root = root
        self.gitDirectory = gitDirectory
        self.commonDirectory = commonDirectory
    }

    /// Reads the worktree's own git directory; a linked worktree keeps it under the common directory's `worktrees/`.
    public static func of(root: FilePath, commonDirectory: FilePath, gitPath: FilePath = GitRunner.defaultGitPath()) async throws -> WatchScope {
        let result = try await GitRunner(repositoryPath: root, gitPath: gitPath).run(["rev-parse", "--absolute-git-dir"])
        let gitDirectory = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return WatchScope(root: RealPath.of(root), gitDirectory: RealPath.of(FilePath(gitDirectory)), commonDirectory: RealPath.of(commonDirectory))
    }

    /// The folders a stream has to watch: the working tree, and the common directory when it lies outside, as for a linked worktree.
    public var watchedPaths: [FilePath] {
        commonDirectory.starts(with: root) ? [root] : [root, commonDirectory]
    }

    /// What a file event changed.
    public enum Change: Sendable, Equatable {
        /// The worktree's own index, which git rewrites under `index.lock` and renames into place, also for the app's own reads.
        case index
        /// Anything else that counts in any case, such as a ref, HEAD or a folder FSEvents could not itemize.
        case other
        /// A file of the working tree, relative to its root as `git check-ignore` takes it; it counts unless git ignores it.
        case workingTreeFile(String)
    }

    /// What an event at `path` changed; nil for noise.
    public func change(at path: FilePath) -> Change? {
        if gitDirectory != commonDirectory, let relative = Self.relative(path, to: gitDirectory) {
            return isOwn(relative) ? gitChange(at: path) : nil
        }
        if let relative = Self.relative(path, to: commonDirectory) {
            return isInCommonDirectory(relative) ? gitChange(at: path) : nil
        }
        guard let relative = Self.relative(path, to: root) else { return nil }
        if relative.isEmpty { return .other }
        // A nested `.git` belongs to a submodule or another repository: a status there rewrites its index, which would set off the next refresh, and `git check-ignore` never reports it as ignored. A linked worktree's `.git` file never changes.
        if relative.contains(".git") { return nil }
        return .workingTreeFile(relative.joined(separator: "/"))
    }

    private func gitChange(at path: FilePath) -> Change {
        path == gitDirectory.appending("index") ? .index : .other
    }

    private func isOwn(_ parts: [Substring]) -> Bool {
        guard let first = parts.first else { return true }
        if parts.last?.hasSuffix(".lock") == true { return false }
        if Self.ownFolders.contains(String(first)) { return true }
        return parts.count == 1 && Self.ownFiles.contains(String(first))
    }

    private func isInCommonDirectory(_ parts: [Substring]) -> Bool {
        guard let first = parts.first else { return true }
        if parts.last?.hasSuffix(".lock") == true { return false }
        switch first {
        case "objects", "hooks", "info", "modules", "lfs":
            return false
        case "refs":
            return true
        case "logs":
            // The stash list lives in the stash reflog; every other reflog only follows a ref that changes as well.
            return parts.count == 3 && parts[1] == "refs" && parts[2] == "stash"
        case "worktrees":
            // Another worktree's HEAD moves its row in the sidebar; adding or removing a worktree changes the list.
            return parts.count <= 2 || (parts.count == 3 && parts[2] == "HEAD")
        default:
            if parts.count == 1, Self.sharedFiles.contains(String(first)) { return true }
            // The main worktree's own files sit at the top of the common directory; for a linked worktree its HEAD is another worktree's.
            if gitDirectory == commonDirectory { return isOwn(parts) }
            return parts.count == 1 && first == "HEAD"
        }
    }

    private static func relative(_ path: FilePath, to base: FilePath) -> [Substring]? {
        guard path.starts(with: base) else { return nil }
        return path.components.dropFirst(base.components.count).map { Substring($0.string) }
    }
}
