import GitEngine
import XCTest
@testable import GitBonsai

/// The one sentence a failed git command is reported with, and which failures offer a retry or pass as a toast.
@MainActor
final class GitFailureTextTests: XCTestCase {
    private func summary(_ stderr: String, exitCode: Int32 = 1) -> String {
        GitFailureText.summary(of: GitError(arguments: ["test"], exitCode: exitCode, stderr: stderr)).plain
    }

    func testConflictsNameThreePathsAndCountTheRest() {
        let stderr = (1...5).map { "CONFLICT (content): Merge conflict in f\($0).txt" }.joined(separator: "\n")
        XCTAssertEqual(summary(stderr), "Conflicts in f1.txt, f2.txt, f3.txt and 2 more.")
        XCTAssertEqual(summary("CONFLICT (content): Merge conflict in only.txt"), "Conflicts in only.txt.")
    }

    func testLocalChangesNameTheirPathsOrSayItInGeneral() {
        let named = "error: Your local changes to the following files would be overwritten by checkout:\n\ta.txt\n\tb.txt\nPlease commit your changes or stash them before you switch branches.\nAborting"
        XCTAssertEqual(summary(named), "Local changes would be overwritten: a.txt, b.txt.")
        XCTAssertEqual(summary("error: The following untracked working tree files would be overwritten by merge:\nAborting"), "Local changes would be overwritten.")
    }

    func testStepThatDidNotApplyNamesItsCommitAndSubject() {
        XCTAssertEqual(summary("error: could not apply 1a2b3c4... Add the parser"), "Commit 1a2b3c4 “Add the parser” could not be applied.")
        XCTAssertEqual(summary("error: could not revert 1a2b3c4"), "Commit 1a2b3c4 could not be reverted.")
    }

    /// Refusals the app normally answers itself still read as git's words, capitalized, when one reaches the user.
    func testRefusalReachingTheUserShowsGitsMessage() {
        XCTAssertEqual(summary("error: the branch 'topic' is not fully merged.\nhint: If you are sure you want to delete it, run 'git branch -D topic'"), "The branch 'topic' is not fully merged.")
    }

    func testOtherFailuresShowGitsFirstMessageOrTheExitCode() {
        XCTAssertEqual(summary("warning: something\nfatal: not a git repository (or any of the parent directories): .git"), "Not a git repository (or any of the parent directories): .git")
        XCTAssertEqual(summary("", exitCode: 128), "git reports an error (exit code 128).")
    }

    func testOnlyLocalChangesOfferARetryAndOnlyPassingFailuresAreToasts() {
        func error(_ stderr: String) -> GitError { GitError(arguments: ["test"], exitCode: 1, stderr: stderr) }
        XCTAssertTrue(GitFailureText.isBlockedByLocalChanges(error("error: Your local changes to the following files would be overwritten by merge:\n\ta.txt")))
        XCTAssertTrue(GitFailureText.isBlockedByLocalChanges(error("error: cannot rebase: You have unstaged changes.")))
        XCTAssertFalse(GitFailureText.isBlockedByLocalChanges(error("CONFLICT (content): Merge conflict in a.txt")))
        XCTAssertTrue(GitFailureText.isPassing(error("fatal: unable to access 'https://example.invalid/': Could not resolve host: example.invalid")))
        XCTAssertFalse(GitFailureText.isPassing(error("fatal: Authentication failed for 'https://example.com/'")))
    }

    func testAnErrorThatIsNotGitsKeepsItsOwnDescription() {
        struct Failure: LocalizedError { var errorDescription: String? { "The folder is gone." } }
        XCTAssertEqual(GitFailureText.summary(of: Failure()).plain, "The folder is gone.")
        XCTAssertNil(GitFailureText.details(of: Failure()))
    }
}
