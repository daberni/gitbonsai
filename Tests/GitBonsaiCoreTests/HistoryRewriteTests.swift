import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Reword and the interactive rebase against a fixture repository with commits a, b and c on main.
@MainActor
final class HistoryRewriteTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "rewrite")
        _ = try repo.commit("a", file: "a.txt")
        _ = try repo.commit("b", file: "b.txt")
        _ = try repo.commit("c", file: "c.txt")
        loaded = try await LoadedRepository(repo)
    }

    override func tearDown() async throws {
        loaded.loader.close()
        repo.remove()
    }

    private func subjects() throws -> [String] {
        try repo.git("log", "--format=%s").split(separator: "\n").map(String.init)
    }

    // MARK: Interactive rebase

    private func dropB(_ model: InteractiveRebaseUseCase.Model) -> Bool {
        guard let index = model.steps.indices.first(where: { model.subject(at: $0) == "b" }) else { return false }
        model.setAction(.drop, at: index)
        return true
    }

    /// What the delegate leaves in the model is the todo git runs: dropping "b" in place on "a" leaves "c" on top of "a".
    func testInteractiveRebaseRunsTheTodoAsEdited() async throws {
        let spy = InteractiveRebaseSpy()
        spy.answer = dropB
        let rebase = InteractiveRebaseUseCase(context: loaded.context)
        rebase.delegate = spy
        rebase.planRebase(branch: .localBranch("main"), onto: try loaded.commit(subject: "a"), namedRef: nil, detection: .plain(moving: 0))
        try await waitUntil { (try? self.subjects()) == ["c", "a"] }
        XCTAssertEqual(spy.asked, 1)
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// The sheet shows git's own list: with `rebase.autoSquash` a `fixup!` commit starts under its target; started as shown, it melts in.
    func testInteractiveRebaseShowsGitsAutosquashedList() async throws {
        _ = try repo.commit("fixup! b", file: "b.txt", contents: "fixed\n")
        try repo.git("config", "rebase.autoSquash", "true")
        loaded.loader.close()
        loaded = try await LoadedRepository(repo)
        let spy = InteractiveRebaseSpy()
        var shown: [String] = []
        spy.answer = { model in
            shown = model.steps.map { "\($0.action.rawValue) \($0.commit?.subject ?? "")" }
            return true
        }
        let rebase = InteractiveRebaseUseCase(context: loaded.context)
        rebase.delegate = spy
        rebase.planRebase(branch: .localBranch("main"), onto: try loaded.commit(subject: "a"), namedRef: nil, detection: .plain(moving: 0))
        try await waitUntil { (try? self.subjects()) == ["c", "b", "a"] }
        XCTAssertEqual(shown, ["pick b", "fixup fixup! b", "pick c"])
        XCTAssertEqual(try repo.git("show", "HEAD~1:b.txt"), "fixed")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// A parent branch squash-merged into main: git lists its commits from the merge base on, and the sheet starts them as drop, so only the branch's own commit lands on main.
    func testSquashMergedParentCommitsStartAsDrop() async throws {
        try repo.git("checkout", "-q", "-b", "parent")
        _ = try repo.commit("p1", file: "p1.txt")
        _ = try repo.commit("p2", file: "p2.txt")
        try repo.git("checkout", "-q", "-b", "topic")
        _ = try repo.commit("t1", file: "t1.txt")
        try repo.git("checkout", "-q", "main")
        try repo.git("merge", "-q", "--squash", "parent")
        try repo.git("commit", "-q", "-m", "Squash parent")
        try repo.git("checkout", "-q", "topic")
        loaded.loader.close()
        loaded = try await LoadedRepository(repo)
        let target = try loaded.commit(subject: "Squash parent")
        let detection = await loaded.context.repository.detectRebaseBase(of: .localBranch("topic"), onto: target.id, targetRef: .localBranch("main"))
        let spy = InteractiveRebaseSpy()
        var shown: [String] = []
        spy.answer = { model in
            shown = model.steps.map { "\($0.action.rawValue) \($0.commit?.subject ?? "")" }
            return true
        }
        let rebase = InteractiveRebaseUseCase(context: loaded.context)
        rebase.delegate = spy
        rebase.planRebase(branch: .localBranch("topic"), onto: target, namedRef: .localBranch("main"), detection: detection)
        try await waitUntil { (try? self.subjects()) == ["t1", "Squash parent", "c", "b", "a"] }
        XCTAssertEqual(shown, ["drop p1", "drop p2", "pick t1"])
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// A fixup of a squash-merged commit has nothing to fold into once that commit is dropped; its change is not on the target, so it starts as a pick and the plan can start.
    func testFixupOfSquashMergedCommitStartsAsPick() async throws {
        try repo.git("config", "rebase.autoSquash", "true")
        try repo.git("checkout", "-q", "-b", "topic")
        _ = try repo.commit("p1", file: "p1.txt")
        try repo.git("checkout", "-q", "main")
        try repo.git("merge", "-q", "--squash", "topic")
        try repo.git("commit", "-q", "-m", "Squash p1")
        try repo.git("checkout", "-q", "topic")
        _ = try repo.commit("t1", file: "t1.txt")
        _ = try repo.commit("fixup! p1", file: "p1-fix.txt")
        loaded.loader.close()
        loaded = try await LoadedRepository(repo)
        let target = try loaded.commit(subject: "Squash p1")
        let detection = await loaded.context.repository.detectRebaseBase(of: .localBranch("topic"), onto: target.id, targetRef: .localBranch("main"))
        let spy = InteractiveRebaseSpy()
        var shown: [String] = []
        var canStart = false
        spy.answer = { model in
            shown = model.steps.map { "\($0.action.rawValue) \($0.commit?.subject ?? "")" }
            canStart = model.canStart
            return true
        }
        let rebase = InteractiveRebaseUseCase(context: loaded.context)
        rebase.delegate = spy
        rebase.planRebase(branch: .localBranch("topic"), onto: target, namedRef: .localBranch("main"), detection: detection)
        try await waitUntil { (try? self.subjects()) == ["t1", "fixup! p1", "Squash p1", "c", "b", "a"] }
        XCTAssertEqual(shown, ["drop p1", "pick fixup! p1", "pick t1"])
        XCTAssertTrue(canStart)
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// A rebase left waiting for its plan, as after a restart with the sheet open, opens the sheet again and runs what it is answered.
    func testWaitingPlanOpensAgainAndRuns() async throws {
        let base = try repo.objectName("HEAD~2")
        _ = try await loaded.context.worktree.beginPlannedRebase(from: base, onto: base, targetRef: nil)
        let spy = InteractiveRebaseSpy()
        spy.answer = dropB
        let rebase = InteractiveRebaseUseCase(context: loaded.context)
        rebase.delegate = spy
        rebase.resumePlan()
        try await waitUntil { (try? self.subjects()) == ["c", "a"] }
        XCTAssertEqual(try repo.git("symbolic-ref", "HEAD"), "refs/heads/main")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// A plan left unanswered runs nothing.
    func testCancelledInteractiveRebaseLeavesTheHistory() async throws {
        let head = try repo.objectName("HEAD")
        let spy = InteractiveRebaseSpy()
        let rebase = InteractiveRebaseUseCase(context: loaded.context)
        rebase.delegate = spy
        rebase.planRebase(branch: .localBranch("main"), onto: try loaded.commit(subject: "a"), namedRef: nil, detection: .plain(moving: 0))
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.asked, 1)
        XCTAssertEqual(try repo.git("symbolic-ref", "HEAD"), "refs/heads/main")
        XCTAssertEqual(try repo.objectName("HEAD"), head)
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.path + "/.git/rebase-merge"), "leaving the sheet aborts git's rebase")
    }

    // MARK: Reword

    private func reword(_ host: FakeMessageHost, delegate: RewordSpy? = nil) -> RewordUseCase {
        let reword = RewordUseCase(context: loaded.context, host: host, rebase: InteractiveRebaseUseCase(context: loaded.context))
        reword.delegate = delegate
        return reword
    }

    /// Opens the editor on `commit` and waits until the plan is ready.
    private func edit(_ commit: Commit, with reword: RewordUseCase, host: FakeMessageHost) async throws -> FakeMessageEditor {
        reword.begin(commit)
        let editor = try XCTUnwrap(host.editor)
        try await waitUntil { editor.canSave }
        return editor
    }

    func testRewordHeadAloneAmendsWithoutIncludingStagedChanges() async throws {
        try repo.write("staged.txt", "staged\n")
        try repo.git("add", "staged.txt")
        await loaded.loader.refresh()
        let tree = try repo.objectName("HEAD^{tree}")
        let before = try repo.objectName("HEAD")
        let host = FakeMessageHost()
        let reword = reword(host)
        let editor = try await edit(try loaded.commit(subject: "c"), with: reword, host: host)
        XCTAssertEqual(editor.note?.stagedStayOut, true)
        editor.message = "c, reworded"
        editor.onSave?()
        try await waitUntil { !reword.isEditing }

        XCTAssertEqual(try subjects(), ["c, reworded", "b", "a"])
        XCTAssertEqual(try repo.objectName("HEAD^{tree}"), tree)
        XCTAssertEqual(try repo.git("status", "--porcelain=v1"), "A  staged.txt")
        guard case .completed(let command, _)? = loaded.notes.first else { return XCTFail("Missing Reword command") }
        XCTAssertEqual(command, "git commit --amend --only")

        let offer = try XCTUnwrap(loaded.context.undoOffer, "the amend can be undone from the status line")
        try await loaded.state.worktree.undo(offer.step)
        XCTAssertEqual(try repo.objectName("HEAD"), before)
        XCTAssertEqual(try repo.git("status", "--porcelain=v1"), "A  staged.txt", "the soft reset leaves the staged file staged")
    }

    func testRewordHeadWithStackedBranchRebasesBothBranches() async throws {
        try repo.git("branch", "stacked")
        let commit = try loaded.commit(subject: "c")
        let host = FakeMessageHost()
        let reword = reword(host)
        let editor = try await edit(commit, with: reword, host: host)
        editor.message = "c, reworded"
        editor.onSave?()
        try await waitUntil { !reword.isEditing }

        let rewritten = try repo.objectName("HEAD")
        XCTAssertNotEqual(rewritten, commit.id)
        XCTAssertEqual(try repo.objectName("stacked"), rewritten)
        XCTAssertEqual(try subjects(), ["c, reworded", "b", "a"])
        guard case .completed(let command, _)? = loaded.notes.first else { return XCTFail("Missing Reword command") }
        XCTAssertEqual(command, "git rebase -i (reword \(commit.shortID))")
    }

    func testRewordRefusesToSaveWhenAMergeStartsDuringEditing() async throws {
        try repo.git("switch", "-c", "incoming")
        _ = try repo.commit("incoming", file: "incoming.txt")
        try repo.git("switch", "main")
        let commit = try loaded.commit(subject: "c")
        let host = FakeMessageHost()
        let spy = RewordSpy()
        let reword = reword(host, delegate: spy)
        let editor = try await edit(commit, with: reword, host: host)
        try repo.git("merge", "--no-ff", "--no-commit", "incoming")
        editor.message = "c, reworded"
        editor.onSave?()
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])

        XCTAssertTrue(reword.isEditing, "a running merge leaves the editor open for another try")
        XCTAssertFalse(editor.isSaving)
        XCTAssertEqual(spy.failures.count, 1)
        XCTAssertEqual(try repo.objectName("HEAD"), commit.id)
        XCTAssertEqual(try repo.objectName("MERGE_HEAD"), try repo.objectName("incoming"))
    }

    /// Saving the edited message of a commit below HEAD rewrites it and the commits above, keeping their subjects.
    func testRewordBelowHeadRewritesTheMessage() async throws {
        let host = FakeMessageHost()
        let spy = RewordSpy()
        let reword = reword(host, delegate: spy)
        let editor = try await edit(try loaded.commit(subject: "b"), with: reword, host: host)
        editor.message = "b, reworded"
        editor.onSave?()
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try subjects(), ["c", "b, reworded", "a"])
        XCTAssertFalse(reword.isEditing)
        XCTAssertEqual(host.refusals, 0)
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// The root commit has no parent to rebase from; the host is told so and no editor opens.
    func testRewordRefusedOnTheRootCommit() throws {
        let host = FakeMessageHost()
        reword(host).begin(try loaded.commit(subject: "a"))
        XCTAssertNil(host.editor)
        XCTAssertEqual(host.refusals, 1)
    }
}
