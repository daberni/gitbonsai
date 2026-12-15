import XCTest
import GitBonsaiTestSupport
@testable import GitEngine

/// `ignoresAll` decides which file bursts a tab drops: a build's output under any ignored name, never a tracked file.
final class IgnoredFilesTests: XCTestCase {
    var fixture: FixtureRepo!

    override func setUpWithError() throws {
        fixture = try FixtureRepo(name: "ignored")
        try fixture.write(".gitignore", "target/\n")
        try fixture.commit("ignore target")
    }

    override func tearDown() {
        fixture.remove()
    }

    func testFilesAndFoldersUnderAnIgnoredFolderAreIgnored() async throws {
        try fixture.write("modules/x/target/A.class", "a\n")
        let ignored = await fixture.worktree.ignoresAll(["modules/x/target/A.class", "modules/x/target", "modules/x/target/A.class"])
        XCTAssertTrue(ignored, "an existing folder matches `target/` without its slash")
        let mixed = await fixture.worktree.ignoresAll(["modules/x/target/A.class", "README.md"])
        XCTAssertFalse(mixed)
        let none = await fixture.worktree.ignoresAll([])
        XCTAssertFalse(none)
    }

    /// git ignores only untracked paths: a tracked file inside an ignored folder still counts.
    func testATrackedFileInAnIgnoredFolderIsNotIgnored() async throws {
        try fixture.write("target/kept.txt", "one\n")
        try fixture.git("add", "-f", "target/kept.txt")
        try fixture.commit("keep a file in target")
        let ignored = await fixture.worktree.ignoresAll(["target/kept.txt"])
        XCTAssertFalse(ignored)
    }

    /// The rules are read on every call, so an edited `.gitignore` applies to the next burst.
    func testAChangedGitignoreAppliesAtOnce() async throws {
        let before = await fixture.worktree.ignoresAll(["out/a.txt"])
        XCTAssertFalse(before)
        try fixture.write(".gitignore", "target/\nout/\n")
        try fixture.write("out/a.txt", "a\n")
        let after = await fixture.worktree.ignoresAll(["out/a.txt"])
        XCTAssertTrue(after)
    }
}
