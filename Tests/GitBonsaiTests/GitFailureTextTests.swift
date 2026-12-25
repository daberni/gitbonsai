import GitEngine
import XCTest
@testable import GitBonsai

/// The one sentence a failed git command is reported with, and which failures offer a retry.
@MainActor
final class GitFailureTextTests: XCTestCase {
    private func summary(_ stderr: String, exitCode: Int32 = 1) -> String {
        GitError(arguments: ["test"], exitCode: exitCode, stderr: stderr).summary.plain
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

    func testRefThatMovedIsNamed() {
        XCTAssertEqual(summary("fatal: update_ref failed for ref 'refs/heads/topic': cannot lock ref 'refs/heads/topic': is at 1a2b3c4 but expected 5d6e7f8", exitCode: 128), "topic has moved in the meantime and was left as it is.")
    }

    /// Refusals the app normally answers itself still read as git's words, capitalized, when one reaches the user.
    func testRefusalReachingTheUserShowsGitsMessage() {
        XCTAssertEqual(summary("error: the branch 'topic' is not fully merged.\nhint: If you are sure you want to delete it, run 'git branch -D topic'"), "The branch 'topic' is not fully merged.")
    }

    func testOtherFailuresShowGitsFirstMessageOrTheExitCode() {
        XCTAssertEqual(summary("warning: something\nfatal: not a git repository (or any of the parent directories): .git"), "Not a git repository (or any of the parent directories): .git")
        XCTAssertEqual(summary("", exitCode: 128), "git reports an error (exit code 128).")
    }

    func testDetailsShowTheOutputAsATerminalWould() {
        let error = GitError(arguments: ["fetch"], exitCode: 128, stderr: "\nReceiving objects:  10%\rReceiving objects: 100%\nfatal: early EOF\n\n")
        XCTAssertEqual(error.details, "Receiving objects: 100%\nfatal: early EOF")
        XCTAssertNil(GitError(arguments: ["test"], exitCode: 1, stderr: "").details)
    }
}
