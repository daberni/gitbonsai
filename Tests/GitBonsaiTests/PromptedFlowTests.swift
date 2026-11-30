import GitEngine
import XCTest
@testable import GitBonsai

/// Flows that ask through `Prompting` or drive a form protocol, run without a window against a fixture repository: the answer given in code is what git runs.
@MainActor
final class PromptedFlowTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "prompted")
        _ = try repo.commit("a", file: "a.txt")
        _ = try repo.commit("b", file: "b.txt")
        _ = try repo.commit("c", file: "c.txt")
        tab = TabFixture(repo)
        try await tab.load()
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        repo.remove()
    }

    private func subjects() throws -> [String] {
        try repo.git("log", "--format=%s").split(separator: "\n").map(String.init)
    }

    /// Amend loads the last message into the form; committing replaces HEAD instead of adding a commit, and the form is empty again afterwards.
    func testCommitWithAmendReplacesHead() async throws {
        let parent = try repo.objectName("HEAD~1")
        let form = FakeCommitForm()
        let commit = CommitUseCase(context: tab.context, form: form)
        commit.beginAmend()
        try await waitUntil { form.subjectText == "c" }
        form.subjectText = "c, amended"
        form.onCommit?()
        try await waitUntil { (try? self.subjects().first) == "c, amended" && !form.isAmend }
        XCTAssertEqual(try subjects(), ["c, amended", "b", "a"])
        XCTAssertEqual(try repo.objectName("HEAD~1"), parent)
        XCTAssertEqual(form.subjectText, "")
        XCTAssertEqual(tab.prompter.reports, [])
    }

    /// The sheet is offered the existing branches with HEAD preselected; a request with checkout creates the branch there and switches to it.
    func testCreatingABranchWithCheckoutSwitchesToIt() async throws {
        var offered: NewBranchQuestion?
        tab.prompter.newBranchAnswer = { question in
            offered = question
            return question.selection.map { NewBranchRequest(name: "topic", start: $0.revision, follow: .checkout) }
        }
        CreateBranchUseCase(context: tab.context).show()
        try await waitUntil { (try? self.repo.git("rev-parse", "--abbrev-ref", "HEAD")) == "topic" }
        XCTAssertEqual(offered?.existingBranches, ["main"])
        XCTAssertEqual(try repo.objectName("topic"), try repo.objectName("main"))
        XCTAssertEqual(tab.prompter.asked, ["New Branch"])
    }

    /// What the sheet leaves in the model is the todo git runs: dropping "b" in place on "a" leaves "c" on top of "a".
    func testInteractiveRebaseRunsTheTodoAsEdited() async throws {
        tab.prompter.rebaseTodoAnswer = { question in
            guard let index = question.model.steps.indices.first(where: { question.model.subject(at: $0) == "b" }) else { return false }
            question.model.setAction(.drop, at: index)
            return true
        }
        let base = try XCTUnwrap(tab.model.history.commits.first { $0.subject == "a" })
        tab.commitActions.interactiveRebase.openSheet(branch: .localBranch("main"), onto: base, targetName: RefString(verbatim: "a"), detection: .plain(moving: 0))
        try await waitUntil { (try? self.subjects()) == ["c", "a"] }
        XCTAssertEqual(tab.prompter.asked, ["Interactive Rebase"])
        XCTAssertEqual(tab.prompter.reports, [])
    }

    /// A cancelled sheet runs nothing.
    func testCancelledInteractiveRebaseLeavesTheHistory() async throws {
        let head = try repo.objectName("HEAD")
        let base = try XCTUnwrap(tab.model.history.commits.first { $0.subject == "a" })
        tab.commitActions.interactiveRebase.openSheet(branch: .localBranch("main"), onto: base, targetName: RefString(verbatim: "a"), detection: .plain(moving: 0))
        try await waitUntil { self.tab.prompter.asked == ["Interactive Rebase"] }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try repo.objectName("HEAD"), head)
    }

    /// Saving the edited message of a commit below HEAD rewrites it and the commits above, keeping their subjects.
    func testRewordBelowHeadRewritesTheMessage() async throws {
        let host = FakeMessageHost()
        let commit = try XCTUnwrap(tab.model.history.commits.first { $0.subject == "b" })
        let reword = RewordUseCase(context: tab.context, host: host) { _ in .allowed }
        reword.begin(commit)
        let editor = try XCTUnwrap(host.editor)
        try await waitUntil { editor.canSave }
        editor.message = "b, reworded"
        editor.onSave?()
        try await waitUntil { (try? self.subjects()) == ["c", "b, reworded", "a"] }
        try await waitUntil { !reword.isEditing }
        XCTAssertEqual(host.refusals, 0)
        XCTAssertEqual(tab.prompter.reports, [])
    }

    /// The root commit has no parent to rebase from; the host is told so and no editor opens.
    func testRewordRefusedWhereAccessIsDisabled() throws {
        let host = FakeMessageHost()
        let commit = try XCTUnwrap(tab.model.history.commits.first { $0.subject == "a" })
        let reword = RewordUseCase(context: tab.context, host: host) { _ in .disabled("root") }
        reword.begin(commit)
        XCTAssertNil(host.editor)
        XCTAssertEqual(host.refusals, 1)
    }
}

/// The commit form without a view: what is typed and ticked, and the button's state as the use case sets it.
@MainActor
private final class FakeCommitForm: CommitForm {
    var subjectText = ""
    var bodyText = ""
    var isAmend = false
    var isSignOff = false
    var isShiftHeld = false
    var onEdit: (() -> Void)?
    var onAmendChanged: ((Bool) -> Void)?
    var onCommit: (() -> Void)?
    var onAmendCommit: (() -> Void)?
    var onCommitAll: (() -> Void)?
    var onShiftChanged: (() -> Void)?
    private(set) var canCommit = false

    func show(signing: String?, canCommit: Bool, buttonTitle: LocalizedStringResource) {
        self.canCommit = canCommit
    }
}

/// A detail panel that hands out editors without views.
@MainActor
private final class FakeMessageHost: MessageEditingHost {
    private(set) var editor: FakeMessageEditor?
    private(set) var refusals = 0

    func beginEditingMessage(of commitID: ObjectName, message: String) -> (any MessageEditor)? {
        let editor = FakeMessageEditor(message: message)
        self.editor = editor
        return editor
    }

    func endEditingMessage() {
        editor?.isShown = false
    }

    func refuseEditing() {
        refusals += 1
    }
}

@MainActor
private final class FakeMessageEditor: MessageEditor {
    var message: String
    var canSave = false
    var isSaving = false
    var isShown = true
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    private(set) var note: String?

    init(message: String) {
        self.message = message
    }

    var isSaveEnabled: Bool { canSave && !isSaving }
    func focus() {}
    func showNote(_ text: RefString) { note = text.plain }
}
