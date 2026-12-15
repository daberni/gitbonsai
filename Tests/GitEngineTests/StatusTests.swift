import GitBonsaiTestSupport
import Foundation
import XCTest
@testable import GitEngine

final class StatusTests: XCTestCase {
    /// Without the untracked cache in the index, every status on a large working tree scans each folder again.
    func testStatusKeepsTheUntrackedCacheForAllUntrackedFiles() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        _ = try fixture.commit("base")
        try fixture.git("config", "core.untrackedCache", "true")
        try fixture.write("new folder/untracked.txt", "u\n")

        let status = try await fixture.worktree.status()

        XCTAssertEqual(status.entries.map(\.path), ["new folder/untracked.txt"])
        let index = try Data(contentsOf: fixture.url.appending(path: ".git/index"))
        XCTAssertNotNil(index.range(of: Data("UNTR".utf8)), "status left no untracked cache extension in the index")
    }

    func testStagedUnstagedUntrackedRenameAndUnicodePath() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let head = try fixture.commit("base", file: "keep.txt", contents: "keep\n")
        try fixture.write("rename-me.txt", "rename\n")
        try fixture.write("both.txt", "both\n")
        try fixture.git("add", "-A")
        try fixture.git("commit", "-q", "-m", "more")
        let head2 = try fixture.objectName("HEAD")
        _ = head

        try fixture.write("staged.txt", "new\n")
        try fixture.git("add", "staged.txt")
        try fixture.write("keep.txt", "changed\n")
        try fixture.write("both.txt", "staged part\n")
        try fixture.git("add", "both.txt")
        try fixture.write("both.txt", "staged part\nplus unstaged\n")
        try fixture.git("mv", "rename-me.txt", "renamed.txt")
        try fixture.write("Ünïcode Ordner/datei mit leerzeichen.txt", "u\n")

        let status = try await fixture.worktree.status()
        let byPath = Dictionary(uniqueKeysWithValues: status.entries.map { ($0.path, $0) })

        XCTAssertEqual(status.head?.commit, head2)
        XCTAssertEqual(status.head?.branch, .localBranch("main"))

        let staged = try XCTUnwrap(byPath["staged.txt"])
        XCTAssertEqual(staged.indexState, .added)
        XCTAssertEqual(staged.worktreeState, .unmodified)
        XCTAssertTrue(staged.isStaged)

        let unstaged = try XCTUnwrap(byPath["keep.txt"])
        XCTAssertEqual(unstaged.indexState, .unmodified)
        XCTAssertEqual(unstaged.worktreeState, .modified)
        XCTAssertFalse(unstaged.isStaged)

        let both = try XCTUnwrap(byPath["both.txt"])
        XCTAssertEqual(both.indexState, .modified)
        XCTAssertEqual(both.worktreeState, .modified)

        let renamed = try XCTUnwrap(byPath["renamed.txt"])
        XCTAssertEqual(renamed.indexState, .renamed)
        XCTAssertEqual(renamed.originalPath, "rename-me.txt")

        let unicode = try XCTUnwrap(byPath["Ünïcode Ordner/datei mit leerzeichen.txt"])
        XCTAssertTrue(unicode.isUntracked)
        XCTAssertTrue(unicode.hasWorktreeChanges)

        XCTAssertEqual(Set(status.staged.map(\.path)), ["staged.txt", "both.txt", "renamed.txt"])
        XCTAssertEqual(Set(status.unstaged.map(\.path)), ["keep.txt", "both.txt", "Ünïcode Ordner/datei mit leerzeichen.txt"])
        XCTAssertFalse(status.hasConflicts)
    }

    func testConflictAndDetachedHead() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", file: "c.txt", contents: "base\n")
        try fixture.git("checkout", "-q", "-b", "other")
        try fixture.commit("theirs", file: "c.txt", contents: "theirs\n")
        try fixture.git("checkout", "-q", "main")
        let ours = try fixture.commit("ours", file: "c.txt", contents: "ours\n")
        try fixture.git("checkout", "-q", "--detach")
        XCTAssertThrowsError(try fixture.git("merge", "other"))

        let status = try await fixture.worktree.status()

        XCTAssertNil(status.head?.branch)
        XCTAssertEqual(status.head?.commit, ours)
        XCTAssertTrue(status.hasConflicts)
        let conflict = try XCTUnwrap(status.conflicted.first)
        XCTAssertEqual(conflict.path, "c.txt")
        XCTAssertEqual(conflict.conflict, .bothModified)
        XCTAssertEqual(conflict.indexState, .unmerged)
        XCTAssertTrue(status.staged.isEmpty)
    }

    func testUnbornBranchHasNoHead() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.write("new.txt", "x\n")

        let status = try await fixture.worktree.status()

        XCTAssertNil(status.head?.commit)
        XCTAssertEqual(status.head?.branch, .localBranch("main"))
        XCTAssertEqual(status.entries.map(\.path), ["new.txt"])
    }

    /// The branch read afresh has its upstream and the commits on either side; the status itself only knows what is checked out.
    func testBranchReadAfreshHasUpstreamAheadAndBehind() async throws {
        let remote = try FixtureRepo(name: "remote")
        defer { remote.remove() }
        let first = try remote.commit("one")
        try remote.commit("two")
        let fixture = try FixtureRepo(name: "local")
        defer { fixture.remove() }
        try fixture.git("remote", "add", "origin", remote.path)
        try fixture.git("fetch", "-q", "origin")
        try fixture.git("checkout", "-q", "-b", "main", "--track", "origin/main")
        try fixture.git("reset", "-q", "--hard", first)
        try fixture.commit("local", file: "l.txt")
        try fixture.commit("local 2", file: "l2.txt")

        let branch = await fixture.worktree.repository.branch(.localBranch("main"))

        XCTAssertEqual(branch?.upstream, Upstream(remote: "origin", branch: .localBranch("main")))
        XCTAssertEqual(branch?.upstream?.trackingBranch, .remoteBranch("main", on: "origin"))
        XCTAssertEqual(branch?.ahead, 2)
        XCTAssertEqual(branch?.behind, 1)
    }

    /// A submodule with a new commit and a dirty working tree shows as one submodule entry, not as its files.
    func testSubmoduleWithNewCommitAndLocalChanges() async throws {
        let library = try FixtureRepo(name: "status-library")
        defer { library.remove() }
        try library.commit("library")
        let fixture = try FixtureRepo(name: "status-super")
        defer { fixture.remove() }
        try fixture.commit("base")
        try fixture.git("submodule", "add", "-q", library.path, "modules/library")
        try fixture.git("commit", "-q", "-m", "Add library")
        let submodule = FixtureRepo(existing: fixture.url.appendingPathComponent("modules/library"))
        try submodule.git("config", "user.name", "Fixture")
        try submodule.git("config", "user.email", "fixture@example.com")
        try submodule.commit("moved on", file: "file.txt", contents: "new\n")
        try submodule.write("file.txt", "dirty\n")

        let status = try await fixture.worktree.status()
        XCTAssertEqual(status.entries.map(\.path), ["modules/library"])
        let entry = try XCTUnwrap(status.entries.first)
        XCTAssertTrue(entry.isSubmodule)
        XCTAssertEqual(entry.worktreeState, .modified)
        XCTAssertEqual(entry.indexState, .unmodified)
    }
}
