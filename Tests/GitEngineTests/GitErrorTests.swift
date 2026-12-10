import XCTest
@testable import GitEngine

final class GitErrorTests: XCTestCase {
    func testOnlyLocalChangesOfferARetry() {
        func error(_ stderr: String) -> GitError { GitError(arguments: ["test"], exitCode: 1, stderr: stderr) }
        XCTAssertTrue(error("error: Your local changes to the following files would be overwritten by merge:\n\ta.txt").isBlockedByLocalChanges)
        XCTAssertTrue(error("error: cannot rebase: You have unstaged changes.").isBlockedByLocalChanges)
        XCTAssertFalse(error("CONFLICT (content): Merge conflict in a.txt").isBlockedByLocalChanges)
    }
}
