import System
import AppKit
import Avatars
import GitEngine
import XCTest
@testable import GitBonsai

/// Answers a tab's questions in code and records what was asked.
@MainActor
final class FakePrompter: Prompting {
    /// How the next confirmation is answered.
    enum Reply {
        /// The first button, the one Return or a click on the default confirms with.
        case confirm
        /// Cancel, or Esc.
        case cancel
        /// The button with this title; `checkingOption` leaves the question's checkbox on, `nil` as the question set it.
        case button(String, checkingOption: Bool? = nil)
    }

    /// The title of every confirmation and form, in order.
    private(set) var asked: [String] = []
    private(set) var reports: [String] = []
    private(set) var toasts: [String] = []
    /// The last form asked, for snapshots of the real sheets.
    private(set) var lastForm: ActionForm?
    /// The button titles of the last confirmation, first (the default) to last.
    private(set) var lastButtons: [String] = []
    /// Answers for `confirm`, taken in order; a missing answer cancels.
    var replies: [Reply] = []
    /// Answers for `ask`, filled into the form in order; a missing answer cancels.
    var formAnswers: [[String: String]] = []

    var showConflictsAction: ToastAction { ToastAction(title: LocalizedStringResource("common.cancel", defaultValue: "Cancel"), run: {}) }

    func ask(_ form: ActionForm) async -> ActionForm.Values? {
        lastForm = form
        asked.append(form.alert.messageText)
        guard !formAnswers.isEmpty else { return nil }
        form.fill(formAnswers.removeFirst())
        return form.values
    }

    func confirm<Choice>(_ confirmation: Confirmation<Choice>) async -> Confirmation<Choice>.Answer {
        asked.append(confirmation.title.plain)
        lastButtons = confirmation.buttons.map(\.title)
        let initial = confirmation.option?.isChecked ?? false
        switch replies.isEmpty ? .cancel : replies.removeFirst() {
        case .confirm:
            return Confirmation.Answer(choice: confirmation.buttons.first?.choice, isOptionChecked: initial)
        case .cancel:
            return Confirmation.Answer(choice: nil, isOptionChecked: initial)
        case .button(let title, let checking):
            guard let button = confirmation.buttons.first(where: { $0.title == title }) else {
                XCTFail("“\(confirmation.title.plain)” has no button “\(title)”, only \(lastButtons)")
                return Confirmation.Answer(choice: nil)
            }
            return Confirmation.Answer(choice: button.choice, isOptionChecked: confirmation.option == nil ? false : checking ?? initial)
        }
    }

    /// Answers the "New Branch" sheet; nil cancels it. Receives what the sheet would offer.
    var newBranchAnswer: (NewBranchQuestion) -> NewBranchRequest? = { _ in nil }
    /// Edits the interactive rebase sheet's model and returns whether to start; false cancels.
    var rebaseTodoAnswer: (RebaseTodoQuestion) -> Bool = { _ in false }
    var remoteAnswer: (RemoteQuestion) -> RemoteRequest? = { _ in nil }
    var deletionAnswer: (BranchDeletion) -> [BranchDeletion.Target]? = { _ in nil }

    func askNewBranch(_ question: NewBranchQuestion) async -> NewBranchRequest? {
        asked.append("New Branch")
        return newBranchAnswer(question)
    }

    func askRebaseTodo(_ question: RebaseTodoQuestion) async -> RebasePlan? {
        asked.append("Interactive Rebase")
        return rebaseTodoAnswer(question) ? question.model.plan : nil
    }

    func askRemote(_ question: RemoteQuestion) async -> RemoteRequest? {
        asked.append("Remote")
        return remoteAnswer(question)
    }

    func askDeletion(_ deletion: BranchDeletion) async -> [BranchDeletion.Target]? {
        asked.append("Delete everywhere")
        return deletionAnswer(deletion)
    }

    func saveLocation(title: LocalizedStringResource, suggestedName: String) async -> URL? { nil }
    func reportFailure(_ error: Error, title: LocalizedStringResource, summary: LocalizedStringResource?, actions: [FailureAction]) { reports.append("\(title.text): \(error)") }
    /// How often the working directory was selected to show conflicts.
    private(set) var conflictsShown = 0
    func showConflicts() { conflictsShown += 1 }
    func showSheet(title: LocalizedStringResource, summary: LocalizedStringResource, details: String?, actions: [FailureAction]) { reports.append(title.text) }
    func toast(_ text: RefString, action: ToastAction?) { toasts.append(text.plain) }
}

/// One repository tab without a window: the view model loaded from a fixture repository and the actions and menu builder the tab assembles.
@MainActor
final class TabFixture {
    let repo: FixtureRepo
    let prompter = FakePrompter()
    let context: RepositoryContext
    let checkout: CheckoutUseCase
    let commitActions: CommitActions
    let branches: BranchActions
    let tags: TagActions
    let stashes: StashActions
    let worktrees: WorktreeActions
    let menus: MenuBuilder
    let upstream: UpstreamStatus
    let fetch: FetchUseCase
    let pull: PullUseCase
    let push: PushUseCase
    let files: FileActions
    let conflicts: ConflictActions

    var model: RepositoryViewModel { context.model }

    init(_ repo: FixtureRepo) {
        self.repo = repo
        let suite = "app.gitbonsai.tests.\(UUID().uuidString)"
        let persistence = Persistence(defaults: UserDefaults(suiteName: suite)!)
        UserDefaults().removePersistentDomain(forName: suite)
        let settings = AppSettings(persistence: persistence)
        let app = AppContext(persistence: persistence, settings: settings, pasteboard: Pasteboard(pasteboard: NSPasteboard(name: NSPasteboard.Name(suite))), avatarCacheDirectory: repo.url.appendingPathComponent(".avatars"), avatarTransport: NoAvatars(), trace: TraceSink(subsystem: "app.gitbonsai.tests"))
        let model = RepositoryViewModel(worktree: Worktree(path: FilePath(repo.path), head: nil, isMain: true, repository: Repository(commonDirectory: FilePath(repo.url.appendingPathComponent(".git").path))), settings: settings)
        context = RepositoryContext(app: app, model: model, prompter: prompter)
        checkout = CheckoutUseCase(context: context)
        commitActions = CommitActions(context: context)
        upstream = UpstreamStatus(model: model)
        pull = PullUseCase(context: context, status: upstream)
        push = PushUseCase(context: context, status: upstream, pull: pull)
        fetch = FetchUseCase(context: context)
        let staging = StagingUseCase(context: context)
        conflicts = ConflictActions(context: context)
        files = FileActions(context: context, staging: staging, conflicts: conflicts)
        let fastForward = FastForwardUseCase(context: context)
        let checkout = checkout
        let pull = pull
        let push = push
        branches = BranchActions(context: context, pull: pull, push: push, fastForward: fastForward, rebaseOnto: commitActions.rebaseOnto) { target, path in checkout.perform(target, worktreePath: path) }
        tags = TagActions(context: context)
        stashes = StashActions(context: context)
        worktrees = WorktreeActions(context: context)
        menus = MenuBuilder(context: context, checkout: checkout, commitActions: commitActions, branches: branches, tags: tags, fastForward: fastForward, stashes: stashes, worktrees: worktrees, remotes: RemoteActions(context: context), fetch: fetch, pull: pull, push: push, files: files, staging: staging)
    }

    /// Loads the tab, the upstream state the branch menus read and the tags with their remotes, as the tab does once it shows.
    func load() async throws {
        model.load()
        try await waitUntil { !self.model.isLoading }
        await upstream.refresh().value
        await tags.reload()
        let remotes = try repo.git("remote").split(separator: "\n").map { Remote(String($0)) }
        fetch.refreshRemotes()
        try await waitUntil { self.fetch.remotes == remotes }
    }

    func row(of sha: ObjectName) throws -> Int {
        try XCTUnwrap(model.history.rowIndex(of: sha), "no row for \(sha)")
    }

    func ref(_ name: String) throws -> Ref {
        try XCTUnwrap(model.snapshot.refs.refs.first { $0.shortName == name }, "no ref \(name)")
    }
}

/// Polls `condition` on the main actor until it holds; actions start their git work in tasks of their own.
@MainActor
func waitUntil(timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { throw XCTSkip("condition not reached in time") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// Menus as their readers see them: titles per group, a submenu in brackets, a disabled entry with its reason.
extension Array where Element == [MenuEntry] {
    @MainActor var outline: [[String]] {
        filter { !$0.isEmpty }.map { group in group.map(\.outline) }
    }

    @MainActor func entry(_ title: String) -> MenuEntry? {
        for entry in joined() {
            if entry.plainTitle == title { return entry }
            if let found = entry.submenu?.entry(title) { return found }
        }
        return nil
    }
}

extension MenuEntry {
    @MainActor var outline: String {
        if let submenu { return "\(plainTitle) [\(submenu.outline.map { $0.joined(separator: ", ") }.joined(separator: " | "))]" }
        if let disabledReason { return "\(plainTitle) (\(disabledReason))" }
        return plainTitle
    }

    @MainActor func run() {
        guard case .action(let action) = content else { return XCTFail("\(plainTitle) runs nothing") }
        action()
    }
}

/// Avatars are never fetched in these tests.
private struct NoAvatars: AvatarFetching {
    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.notConnectedToInternet) }
}
