import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

final class StashTests: XCTestCase {
    private func newest(_ repo: Worktree) async throws -> StashEntry {
        let stashes = try await repo.repository.stashEntries()
        return try XCTUnwrap(stashes.first)
    }

    private func read(_ fixture: FixtureRepo, _ file: String) throws -> String {
        try String(contentsOf: fixture.url.appendingPathComponent(file), encoding: .utf8)
    }

    private func exists(_ fixture: FixtureRepo, _ file: String) -> Bool {
        FileManager.default.fileExists(atPath: fixture.url.appendingPathComponent(file).path)
    }

    func testStashChangesSplitIndexWorkingTreeAndUntrackedFiles() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        try fixture.commit("other", file: "other.txt", contents: "other\n")
        try fixture.write("file.txt", "staged\n")
        _ = try fixture.git("add", "file.txt")
        try fixture.write("file.txt", "staged then edited\n")
        try fixture.write("other.txt", "edited\n")
        try fixture.write("new.txt", "untracked\n")
        let repo = fixture.worktree
        try await repo.stash(message: "mixed", scope: .includingUntracked)
        let stash = try await newest(repo)
        var options = LogOptions()
        options.stashCommits = [stash.commitID]
        var commits: [Commit] = []
        for try await commit in repo.log(options) { commits.append(commit) }
        let commit = try XCTUnwrap(commits.first { $0.id == stash.commitID })

        let changes = try await repo.repository.stashChanges(of: commit)
        XCTAssertEqual(changes.staged.map(\.path), ["file.txt"])
        XCTAssertEqual(Set(changes.unstaged.map(\.path)), ["file.txt", "other.txt"])
        XCTAssertEqual(changes.untracked.map(\.path), ["new.txt"])
        XCTAssertEqual(changes.untrackedCommit, commit.parents[2])
        let staged = try await repo.diff(of: "file.txt", in: .revisions(base: commit.parents[0], target: commit.parents[1]))
        XCTAssertEqual(staged?.hunks.first?.lines.filter { $0.kind == .added }.map(\.text), ["staged"])
        let untracked = try await repo.diff(of: "new.txt", in: .added(commit: commit.parents[2]))
        XCTAssertEqual(untracked?.isNew, true)
    }

    func testPushWithUntrackedAndPopRestoresEverything() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        try fixture.write("file.txt", "changed\n")
        try fixture.write("new.txt", "untracked\n")
        let repo = fixture.worktree

        try await repo.stash(message: "half done", scope: .includingUntracked)
        XCTAssertEqual(try fixture.git("status", "--porcelain"), "", "tracked and untracked changes are both stashed")
        let stashes = try await repo.repository.stashEntries()
        XCTAssertEqual(stashes.count, 1)
        XCTAssertEqual(stashes[0].selector, "stash@{0}")
        XCTAssertEqual(stashes[0].message, "On main: half done")
        XCTAssertEqual(stashes[0].text, "half done")
        XCTAssertEqual(stashes[0].branch, "main")

        try await repo.popStash(stashes[0])
        XCTAssertEqual(try read(fixture, "file.txt"), "changed\n")
        XCTAssertEqual(try read(fixture, "new.txt"), "untracked\n")
        let afterPop = try await repo.repository.stashEntries()
        XCTAssertTrue(afterPop.isEmpty)
    }

    func testPushWithoutUntrackedLeavesUntrackedFilesAndWritesGitsSubject() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        try fixture.write("file.txt", "changed\n")
        try fixture.write("new.txt", "untracked\n")
        let repo = fixture.worktree

        try await repo.stash(message: nil, scope: .tracked)
        XCTAssertEqual(try fixture.git("status", "--porcelain"), "?? new.txt")
        let stash = try await newest(repo)
        XCTAssertTrue(stash.message.hasPrefix("WIP on main: "), stash.message)
        XCTAssertEqual(stash.branch, "main")
        XCTAssertTrue(stash.text.hasSuffix("base"), stash.text)
    }

    func testDefaultMessagePartsNameBranchAndHeadSubject() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("Add the parser", contents: "base\n")
        try fixture.write("file.txt", "changed\n")
        let repo = fixture.worktree

        let parts = await repo.defaultStashMessageParts()
        XCTAssertEqual(parts.branch, .localBranch("main"))
        XCTAssertEqual(parts.subject, "Add the parser")
        let created = try await repo.stash(message: "WIP on main: Add the parser", scope: .includingUntracked)
        XCTAssertEqual(created?.stash.text, "WIP on main: Add the parser")
        XCTAssertEqual(created?.remaining, Data())

        try fixture.git("checkout", "--detach")
        let detached = await repo.defaultStashMessageParts()
        XCTAssertNil(detached.branch)
        XCTAssertEqual(detached.subject, "Add the parser")
    }

    func testNothingToStashReturnsNil() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        let created = try await fixture.worktree.stash(message: "nothing", scope: .includingUntracked)
        XCTAssertNil(created)
    }

    func testStagedScopeStashesOnlyTheIndex() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        try fixture.write("staged.txt", "staged\n")
        try fixture.git("add", "staged.txt")
        try fixture.write("file.txt", "unstaged\n")
        let repo = fixture.worktree

        let created = try await repo.stash(message: "only staged", scope: .staged)
        XCTAssertEqual(try fixture.git("status", "--porcelain"), " M file.txt")
        let remaining = String(decoding: try XCTUnwrap(created?.remaining), as: UTF8.self)
        XCTAssertTrue(remaining.hasPrefix("1 .M ") && remaining.hasSuffix(" file.txt\0"), remaining)
        XCTAssertEqual(try fixture.git("stash", "show", "--name-only", "stash@{0}"), "staged.txt")

        try await repo.undo(.stash(try XCTUnwrap(created)))
        XCTAssertEqual(try fixture.git("status", "--porcelain"), " M file.txt\nA  staged.txt", "undo puts the staged change back into the index")
        XCTAssertEqual(try fixture.git("stash", "list"), "")
    }

    func testUndoRestoresIndexAndUntrackedFiles() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        try fixture.write("file.txt", "changed\n")
        try fixture.write("staged.txt", "staged\n")
        try fixture.git("add", "staged.txt")
        try fixture.write("new.txt", "untracked\n")
        let repo = fixture.worktree

        let stashed = try await repo.stash(message: "undo me", scope: .includingUntracked)
        let created = try XCTUnwrap(stashed)
        let possible = await repo.canUndo(.stash(created))
        XCTAssertTrue(possible)
        try await repo.undo(.stash(created))
        XCTAssertEqual(try fixture.git("status", "--porcelain"), " M file.txt\nA  staged.txt\n?? new.txt")
        XCTAssertEqual(try fixture.git("stash", "list"), "")
    }

    /// Undo must not mix the stash into anything that happened after it.
    func testUndoIsRefusedOnceSomethingElseChanged() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        let repo = fixture.worktree

        try fixture.write("file.txt", "changed\n")
        let first = try await repo.stash(message: "first", scope: .includingUntracked)
        var created = try XCTUnwrap(first)
        try fixture.write("other.txt", "later\n")
        await assertUndo(created, in: repo, fails: .workingTreeChanged)
        try fixture.git("stash", "push", "-q", "-u", "-m", "newer")
        await assertUndo(created, in: repo, fails: .notNewest)
        try fixture.git("stash", "pop", "-q")
        try fixture.git("add", "other.txt")
        try fixture.git("commit", "-qm", "later")
        await assertUndo(created, in: repo, fails: .headMoved)

        try fixture.write("file.txt", "again\n")
        let second = try await repo.stash(message: "second", scope: .includingUntracked)
        created = try XCTUnwrap(second)
        try await repo.undo(.stash(created))
        XCTAssertEqual(try read(fixture, "file.txt"), "again\n")
        XCTAssertEqual(try fixture.git("stash", "list").split(separator: "\n").count, 1, "only the refused first stash is left")
    }

    private func assertUndo(_ created: NewStash, in repo: Worktree, fails expected: StashUndoError, line: UInt = #line) async {
        let possible = await repo.canUndo(.stash(created))
        XCTAssertFalse(possible, line: line)
        do {
            try await repo.undo(.stash(created))
            XCTFail("undo should be refused", line: line)
        } catch {
            XCTAssertEqual(error as? StashUndoError, expected, line: line)
        }
    }

    func testStashOnDetachedHeadHasNoBranch() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let base = try fixture.commit("base")
        try fixture.git("switch", "-q", "--detach", base)
        try fixture.write("file.txt", "changed\n")
        try await fixture.worktree.stash(message: "detached", scope: .includingUntracked)
        let stash = try await newest(fixture.worktree)
        XCTAssertNil(stash.branch)
        XCTAssertEqual(stash.text, "detached")
    }

    func testPopWithConflictKeepsTheStashAndReportsGitsMessage() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        try fixture.write("file.txt", "stashed\n")
        let repo = fixture.worktree
        try await repo.stash(message: "mine", scope: .includingUntracked)
        try fixture.commit("theirs", contents: "committed\n")
        let stash = try await newest(repo)

        do {
            try await repo.popStash(stash)
            XCTFail("the pop must stop on the conflict")
        } catch let error as GitError {
            XCTAssertTrue(error.stoppedOnConflict, error.stderr)
            XCTAssertTrue(error.stderr.contains("file.txt"), error.stderr)
        }
        let kept = try await repo.repository.stashEntries()
        XCTAssertEqual(kept.map(\.commitID), [stash.commitID], "git keeps a stash whose pop conflicted")
        XCTAssertEqual(try fixture.git("status", "--porcelain"), "UU file.txt", "the conflict stays in the working tree")
    }

    func testApplyKeepsAndDropRemovesTheStashNamedByItsCommitAfterTheListShifted() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        let repo = fixture.worktree
        try fixture.write("file.txt", "first\n")
        try await repo.stash(message: "first", scope: .includingUntracked)
        let first = try await newest(repo)
        // Another worktree pushing a stash moves `first` to stash@{1}.
        try fixture.write("file.txt", "second\n")
        try await repo.stash(message: "second", scope: .includingUntracked)

        try await repo.applyStash(first)
        XCTAssertEqual(try read(fixture, "file.txt"), "first\n")
        try fixture.git("checkout", "--", "file.txt")

        try await repo.repository.dropStash(first)
        let remaining = try await repo.repository.stashEntries()
        XCTAssertEqual(remaining.map(\.text), ["second"])

        do {
            try await repo.repository.dropStash(first)
            XCTFail("a stash that is gone must not drop whatever took its number")
        } catch is GitError {}
        let unchanged = try await repo.repository.stashEntries()
        XCTAssertEqual(unchanged.map(\.text), ["second"])
    }

    /// `git stash drop` removes `refs/stash` with the last entry; a leftover ref would keep the dropped commit reachable.
    func testDropOfTheLastStashRemovesTheRef() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        try fixture.write("file.txt", "only\n")
        let repo = fixture.worktree
        try await repo.stash(message: "only", scope: .includingUntracked)

        try await repo.repository.dropStash(try await newest(repo))

        XCTAssertEqual(try fixture.git("for-each-ref", "refs/stash"), "")
    }

    func testDropKeepsTheOtherStashesWhenTheListCannotBeReadAfterwards() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        let repo = fixture.worktree
        for name in ["first", "second", "third"] {
            try fixture.write("file.txt", "\(name)\n")
            try await repo.stash(message: name, scope: .includingUntracked)
        }
        // Once the entry is deleted, every read fails.
        let repository = Repository(commonDirectory: fixture.repository.commonDirectory, gitPath: try fixture.git(running: """
        case " $* " in
            *" reflog delete "*) touch "$0.dropped" ;;
            *" rev-parse "*|*" log "*) [ -e "$0.dropped" ] && { echo "fatal: read failed" >&2; exit 128; } ;;
        esac
        """))

        do {
            try await repository.dropStash(try await newest(repo))
            XCTFail("the failed read is reported")
        } catch let error as GitError {
            XCTAssertEqual(error.kind, .message("read failed"))
        }

        XCTAssertEqual(try fixture.git("stash", "list", "--format=%gs"), "On main: second\nOn main: first")
    }

    func testDropOfTheLastStashKeepsOnePushedMeanwhile() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        let repo = fixture.worktree
        try fixture.write("file.txt", "mine\n")
        try await repo.stash(message: "mine", scope: .includingUntracked)
        try fixture.write("file.txt", "theirs\n")
        let repository = Repository(commonDirectory: fixture.repository.commonDirectory, gitPath: try fixture.git(running: """
        case " $* " in
            *" update-ref -d "*) (cd '\(fixture.path)' && "$git" stash push -q -m theirs) ;;
        esac
        """))

        try? await repository.dropStash(try await newest(repo))

        XCTAssertEqual(try fixture.git("stash", "list", "--format=%gs"), "On main: theirs")
    }

    func testBranchFromStashStartsAtItsBaseAndDropsIt() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let base = try fixture.commit("base", contents: "base\n")
        try fixture.write("file.txt", "stashed\n")
        try fixture.write("new.txt", "untracked\n")
        let repo = fixture.worktree
        try await repo.stash(message: "idea", scope: .includingUntracked)
        try fixture.commit("moved on", contents: "later\n")
        let stash = try await newest(repo)

        try await repo.createBranch(.localBranch("idea"), from: stash)
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "HEAD"), "idea")
        XCTAssertEqual(try fixture.objectName("HEAD"), base)
        XCTAssertEqual(try read(fixture, "file.txt"), "stashed\n")
        XCTAssertTrue(exists(fixture, "new.txt"))
        let remaining = try await repo.repository.stashEntries()
        XCTAssertTrue(remaining.isEmpty)
    }

    /// Another worktree or session may push a stash right after ours: the new entry with our message is ours, whichever is newest.
    func testTheNewStashIsTheOneWithOurMessage() {
        func entry(_ id: String, _ message: String) -> StashEntry { StashEntry(selector: "stash@{0}", commitID: ObjectName(id), message: message, date: Date()) }
        let before = [entry("old", "On main: mine")]
        let after = [entry("theirs", "On work: other"), entry("ours", "On main: mine"), entry("old", "On main: mine")]
        XCTAssertEqual(Repository.newStash(in: after, before: before, message: "mine")?.commitID, "ours")
        XCTAssertNil(Repository.newStash(in: [entry("theirs", "On work: other")] + before, before: before, message: "mine"), "only someone else's stash is new")
        XCTAssertEqual(Repository.newStash(in: [entry("wip", "WIP on main: abc subject")], before: [], message: nil)?.commitID, "wip", "without a message the single new entry is ours")
    }
}
