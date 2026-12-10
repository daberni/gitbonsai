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

    private func dropB(_ question: InteractiveRebaseUseCase.Question) -> Bool {
        guard let index = question.model.steps.indices.first(where: { question.model.subject(at: $0) == "b" }) else { return false }
        question.model.setAction(.drop, at: index)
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
        XCTAssertEqual(try repo.objectName("HEAD"), head)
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
        guard case .command(let command)? = loaded.notes.first else { return XCTFail("Missing Reword command") }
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
        guard case .command(let command)? = loaded.notes.first else { return XCTFail("Missing Reword command") }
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
