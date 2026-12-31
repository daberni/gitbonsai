import Hosting
import GitBonsaiTestSupport
import System
import AppKit
import Avatars
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Answers a tab's questions in code and records what was asked.
@MainActor
final class FakePrompter: Prompting, InteractiveRebaseDelegate {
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
    private(set) var lastNames: String?
    private(set) var reports: [String] = []
    private(set) var failureActions: [FailureAction] = []
    private(set) var toasts: [String] = []
    /// The button titles of the last confirmation, first (the default) to last.
    private(set) var lastButtons: [String] = []
    /// Answers for `confirm`, taken in order; a missing answer cancels.
    var replies: [Reply] = []
    enum FormReply {
        case confirm
        case confirmWithCheckbox(Bool)
    }

    var formReplies: [FormReply] = []
    /// A snapshot drives its own form while it is attached to this window.
    weak var formParent: NSWindow?
    private(set) var isPresentingSnapshotForm = false

    func ask(_ form: FormSheet) async -> FormSheet.Values? {
        if let formParent {
            isPresentingSnapshotForm = true
            defer { isPresentingSnapshotForm = false }
            return await form.run(on: formParent)
        }

        let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: .aqua)
        defer { parent.close() }
        let presentation = Task { await form.run(on: parent) }
        do {
            let window = try await SheetUI.presented(on: parent)
            asked.append(try SheetUI.control(NSTextField.self, identifiedBy: "dialog.title", in: window).accessibilityLabel() ?? "")
            if formReplies.isEmpty {
                try SheetUI.control(NSButton.self, identifiedBy: "formSheet.cancel", in: window).performClick(nil)
            } else {
                if case .confirmWithCheckbox(let checked) = formReplies.removeFirst() {
                    let checkbox = try SheetUI.control(NSButton.self, identifiedBy: "formSheet.checkbox.0", in: window)
                    if (checkbox.state == .on) != checked { checkbox.performClick(nil) }
                }
                try SheetUI.control(NSButton.self, identifiedBy: "formSheet.confirm", in: window).performClick(nil)
            }
        } catch {
            XCTFail("Could not drive the form: \(error)")
            SheetUI.dismiss(on: parent)
        }
        return await presentation.value
    }

    func confirm<Choice>(_ confirmation: Confirmation<Choice>) async -> Confirmation<Choice>.Answer {
        asked.append(confirmation.title.plain)
        lastNames = confirmation.names?.plain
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

    /// Edits the interactive rebase sheet's model and returns whether to start; false cancels.
    var rebaseTodoAnswer: (InteractiveRebaseUseCase.Model) -> Bool = { _ in false }
    weak var rebaseDelegate: (any InteractiveRebaseDelegate)?

    func interactiveRebasePlan(for model: InteractiveRebaseUseCase.Model) async -> RebasePlan? {
        asked.append("Interactive Rebase")
        return rebaseTodoAnswer(model) ? model.plan : nil
    }

    func interactiveRebaseDidStop(onFailedCommand command: String, output: String) {
        rebaseDelegate?.interactiveRebaseDidStop(onFailedCommand: command, output: output)
    }

    func interactiveRebaseDidFail(_ operation: InteractiveRebaseUseCase.Operation, _ failure: ActionRunner.Failure) {
        rebaseDelegate?.interactiveRebaseDidFail(operation, failure)
    }

    func changesLeftInStash(_ left: ChangesLeftInStash) {
        rebaseDelegate?.changesLeftInStash(left)
    }

    func saveLocation(title: LocalizedStringResource, suggestedName: String) async -> URL? { nil }
    func reportFailure(_ error: Error, title: LocalizedStringResource, actions: [FailureAction]) {
        reports.append("\(title.text): \(error)")
        failureActions = actions
    }
    func chooseFailureAction<Choice>(title: LocalizedStringResource, summary: LocalizedStringResource, details: String?, buttons: [Confirmation<Choice>.Button]) async -> Choice? {
        reports.append(title.text)
        lastButtons = buttons.map(\.title)
        guard !buttons.isEmpty else { return nil }
        switch replies.isEmpty ? .cancel : replies.removeFirst() {
        case .confirm: return buttons.first?.choice
        case .cancel: return nil
        case .button(let title, _): return buttons.first { $0.title == title }?.choice
        }
    }

    private(set) var lastToastAction: ToastAction?

    func toast(_ text: RefString, action: ToastAction?) {
        toasts.append(text.plain)
        lastToastAction = action
    }
}

/// One real repository tab with a fixture repository and scripted prompt answers.
@MainActor
final class TabFixture {
    let repo: FixtureRepo
    let prompter = FakePrompter()
    /// The real tab with its prompts answered by the fixture.
    let controller: RepositoryViewController
    let context: TabContext

    var model: RepositoryViewModel { context.model }
    var checkout: CheckoutUseCase { controller.checkout }
    var interactiveRebase: InteractiveRebaseUseCase { controller.interactiveRebase }
    /// A remote was asked for its tags and has not answered yet.
    var isAskingRemoteTags: Bool { model.state.remoteTags.isAsking(model.state.snapshot.remotes) }
    func remoteTagDeletions(_ name: Ref) -> [(remote: Remote, isChecked: Bool)] { TagRules.remoteDeletions(model.state.remoteStates(ofTag: name)) }
    var fileMenus: FileMenus { controller.fileMenus }
    var fetch: FetchUseCase { controller.fetch }
    var push: PushUseCase { controller.push }

    var isWorkingDirectorySelected: Bool {
        guard let row = model.state.history.kinds.firstIndex(of: .wip) else { return false }
        return controller.history.singleSelection?.row == row
    }

    init(_ repo: FixtureRepo, pullRequests: (any PullRequestSource)? = nil, configureDefaults: (UserDefaults) -> Void = { _ in }) {
        self.repo = repo
        let suite = "app.gitbonsai.tests.\(UUID().uuidString)"
        let persistence = Persistence(defaults: UserDefaults(suiteName: suite)!)
        UserDefaults().removePersistentDomain(forName: suite)
        configureDefaults(persistence.defaults)
        let settings = AppSettings(persistence: persistence)
        let app = AppContext(persistence: persistence, settings: settings, pasteboard: Pasteboard(pasteboard: NSPasteboard(name: NSPasteboard.Name(suite))), trash: Trash(move: repo.moveToTrash), avatarCacheDirectory: repo.url.appendingPathComponent(".avatars"), avatarTransport: NoAvatars(), accounts: HostingAccounts(tokens: NoTokens(), providers: [GitHubProvider(transport: NoNetwork())]), trace: TraceSink(subsystem: "app.gitbonsai.tests"), updater: nil)
        let model = RepositoryViewModel(worktree: Worktree(path: FilePath(repo.path), head: nil, isMain: true, repository: Repository(commonDirectory: FilePath(repo.url.appendingPathComponent(".git").path))), settings: settings, pullRequests: pullRequests)
        context = TabContext(app: app, model: model, prompter: prompter)
        controller = RepositoryViewController(context: context)
        controller.interactiveRebase.delegate = prompter
        prompter.rebaseDelegate = controller
    }

    /// Loads the tab and the remote tags.
    func load() async throws {
        model.loader.load()
        try await waitUntil { !self.model.loader.isLoading }
        await model.loader.reloadRemoteTags()
    }

    /// What the status bar shows at the moment, by section.
    func statusBarText(_ section: String = "command") -> String {
        let labels = SheetUI.descendants(of: controller.statusBar).compactMap { $0 as? NSTextField }
        return labels.first { $0.accessibilityIdentifier() == "statusBar.\(section)" && !$0.isHidden }?.stringValue ?? ""
    }

    func row(of sha: ObjectName) throws -> Int {
        try XCTUnwrap(model.state.history.rowIndex(of: sha), "no row for \(sha)")
    }

    func ref(_ name: String) throws -> Ref {
        try XCTUnwrap(model.state.snapshot.refs.refs.first { $0.shortName == name }, "no ref \(name)")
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
struct NoAvatars: AvatarFetching {
    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.notConnectedToInternet) }
}

extension TabFixture {
    /// Reports a runner's failure in this tab, as a delegate does.
    func told(_ title: LocalizedStringResource) -> ActionRunner.FailureHandler {
        { [controller] failure in controller.report(failure, title: title) }
    }
}

/// No signed-in accounts and no network, so a tab under test never asks a hosting service.
struct NoTokens: TokenStore {
    func accounts() throws -> [HostingAccount] { [] }
    func credential(for account: HostingAccount) throws -> HostingCredential? { nil }
    func save(_ credential: HostingCredential, for account: HostingAccount) throws {}
    func remove(_ account: HostingAccount) throws {}
}

/// One signed-in account without a working token, so the accounts pane lists it while nothing reaches the service.
struct OneAccount: TokenStore {
    let login: String
    func accounts() throws -> [HostingAccount] { [HostingAccount(service: .gitHub, login: login)] }
    func credential(for account: HostingAccount) throws -> HostingCredential? { nil }
    func save(_ credential: HostingCredential, for account: HostingAccount) throws {}
    func remove(_ account: HostingAccount) throws {}
}

struct NoNetwork: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.notConnectedToInternet) }
}

extension RepositoryViewController {
    /// Opens files as if they were chosen in the detail panel.
    func openFiles(_ files: [FileSelection]) {
        detail.files.selectedFiles = files
        showDiff(files)
    }

    func openFile(_ file: FileSelection) { openFiles([file]) }
}

extension MenuEntry {
    var plainTitle: String { title.plain }
}

extension NSMenuItem {
    var plainTitle: String { RefText.plain(title) }
}

extension SidebarView {
    var outlineView: SidebarOutlineView { SheetUI.descendants(of: self).lazy.compactMap { $0 as? SidebarOutlineView }.first! }
    func row(of id: String) -> Int? { (0..<outlineView.numberOfRows).first { node(atRow: $0)?.id == id } }
}
