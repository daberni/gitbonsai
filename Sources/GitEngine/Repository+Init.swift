import Foundation
import System

extension Repository {
    /// Makes `folder` a repository with `git init`, creating the folder when it is missing; files already in it stay as they are and untracked.
    /// git names the first branch after `init.defaultBranch`. In a folder that already holds a repository git only reinitializes it, which changes nothing that holds.
    public static func initialize(at folder: FilePath, gitPath: FilePath = GitRunner.defaultGitPath()) async throws {
        let target = URL(fileURLWithPath: folder.string).standardizedFileURL.path
        _ = try await GitRunner(repositoryPath: FilePath(NSTemporaryDirectory()), gitPath: gitPath).runCreating(["init", "--", target]) { _ in }
    }
}
