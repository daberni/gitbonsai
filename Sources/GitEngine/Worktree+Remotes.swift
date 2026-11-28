import Foundation

extension Worktree {
    /// Pulls the current branch from its upstream. A conflict leaves git's merge or rebase in progress and is thrown so that `stoppedOnConflict` holds.
    @discardableResult
    public func pull(_ variant: PullVariant) async throws -> PullResult {
        do {
            return PullResult.parse(try await runner.runWrite(variant.arguments, environment: ["GIT_EDITOR": "true"]))
        } catch let error as GitError {
            throw await mergeConflictError(from: error) ?? error
        }
    }
}
