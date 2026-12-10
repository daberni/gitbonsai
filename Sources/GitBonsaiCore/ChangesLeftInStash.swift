import GitEngine

/// An action went through in `worktree`, but the local changes it set aside stay in the stash named `stash`: they conflicted on their way back in `conflictedPaths`, or git could not bring them back at all and `restoreError` says why.
package struct ChangesLeftInStash: Sendable {
    package let stash: String
    package let worktree: Worktree
    package let conflictedPaths: [String]
    package let restoreError: Error?

    /// git's own `--autostash` conflicted on its way back; git keeps the changes in a stash of that name.
    static func autostash(in worktree: Worktree) async -> ChangesLeftInStash {
        ChangesLeftInStash(stash: "autostash", worktree: worktree, conflictedPaths: await ActionRunner.conflictedFiles(in: worktree), restoreError: nil)
    }
}

/// Every use case that sets local changes aside tells through its delegate when they stay in a stash.
@MainActor
package protocol ChangesLeftInStashReporting: AnyObject {
    func changesLeftInStash(_ left: ChangesLeftInStash)
}

/// The operation failed and the changes set aside for it did not come back cleanly either. Whoever catches it tells the two apart: the failure of the action, and the changes left in the stash.
struct StashedOperationFailure: Error {
    let operationError: Error
    let left: ChangesLeftInStash
}
