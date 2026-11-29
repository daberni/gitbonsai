import AppKit
import GitEngine

/// The commands of a repository tab: those its controllers register, and the ones that belong to the tab as a whole (commit form, worktree, search, opening the folder elsewhere).
extension RepositoryViewController: CommandProvider {
    var commandState: RepositoryCommandState {
        RepositoryCommandState(status: viewModel.status, upstream: viewModel.currentUpstream, remotes: fetchUseCase.remotes, stashCount: viewModel.stashes.count, operation: operationBanner.progress?.kind, remoteRunning: viewModel.remoteActivity.runningKinds)
    }

    var commandProviders: [CommandProvider] {
        [fetchUseCase, pullUseCase, pushUseCase, checkoutUseCase, fastForward, createBranch, stashActions, staging, commitActions.interactiveRebase, commitActions.squash, operationBanner, conflicts]
    }

    /// Every repository command, in the order the empty bar lists them.
    func allCommands() -> [Command] {
        let state = commandState
        let providers = commandProviders.flatMap { $0.commands(state) }
        return providers + commands(state)
    }

    func commands(_ state: RepositoryCommandState) -> [Command] {
        goToRefCommands(state) + relativeCommands() + commitCommands(state) + worktreeCommands(state) + openCommands() + copyCommands(state) + viewCommands()
    }

    // MARK: View

    func viewCommands() -> [Command] {
        // Each title on its own: the compiler extracts only the first branch of a conditional expression into the String Catalog.
        let sidebarTitle: LocalizedStringResource
        if split.showsSidebar { sidebarTitle = LocalizedStringResource("command.hideSidebar.title", defaultValue: "Hide sidebar", bundle: .module) } else { sidebarTitle = LocalizedStringResource("command.showSidebar.title", defaultValue: "Show sidebar", bundle: .module) }
        let detailTitle: LocalizedStringResource
        if split.showsDetail { detailTitle = LocalizedStringResource("command.hideDetail.title", defaultValue: "Hide detail panel", bundle: .module) } else { detailTitle = LocalizedStringResource("command.showDetail.title", defaultValue: "Show detail panel", bundle: .module) }
        return [
            Command(.toggleSidebar, title: sidebarTitle) { [weak self] in self?.split.toggleSidebar() },
            Command(.toggleDetail, title: detailTitle) { [weak self] in self?.split.toggleDetail() },
        ]
    }

    // MARK: Commit form

    func commitCommands(_ state: RepositoryCommandState) -> [Command] {
        [
            Command(.commit, context: state.stagedCount > 0 ? String(localized: "command.commit.stagedCount", defaultValue: "\(state.stagedCount) staged", bundle: .module, comment: "Count of staged files after the Commit command.") : nil, blocker: CommandRules.commit(state)) { [weak self] in self?.showCommitForm(amend: false) },
            Command(.commitAll, blocker: CommandRules.commitAll(state)) { [weak self] in self?.showCommitForm(amend: false) },
            Command(.amend, blocker: CommandRules.amend(state)) { [weak self] in self?.showCommitForm(amend: true) },
            Command(.editMessage, context: selectedCommitForMessage?.shortID, disabledReason: editMessageReason) { [weak self] in self?.editSelectedCommitMessage() },
        ]
    }

    /// Selects the working directory so the commit form shows, and puts the cursor into its subject; amend ticks the box and loads the last message.
    func showCommitForm(amend: Bool) {
        if let row = viewModel.currentRow { history.select(row: row, scroll: true) }
        if amend {
            commitUseCase.beginAmend()
            rightColumn.showsBar = showsCommitForm(at: singleSelectedRow)
        }
        commitUseCase.form.focusSubject()
    }

    // MARK: Worktrees and search

    func worktreeCommands(_ state: RepositoryCommandState) -> [Command] {
        let others = viewModel.worktrees.map(\.worktree).filter { !viewModel.isCurrent($0) && !$0.isBare && !$0.isPrunable }
        let current = (repositoryPath as NSString).lastPathComponent
        return [
            Command(.switchWorktree, context: current, disabledReason: others.isEmpty ? LocalizedStringResource("command.switchWorktree.noOther", defaultValue: "No other worktree", bundle: .module) : nil, action: .choose(placeholder: LocalizedStringResource("command.switchWorktree.searchPlaceholder", defaultValue: "Search worktrees", bundle: .module)) { [weak self] in
                others.map { worktree in
                    let folder = (worktree.path as NSString).lastPathComponent
                    return Command(id: worktree.path, title: .verbatim(folder), glyph: .glyph(.worktree(worktree)), context: worktree.branch?.rawValue ?? String(localized: "common.detachedHead", defaultValue: "Detached HEAD", bundle: .module)) { _ = self?.onSwitchWorktree?(worktree) }
                }
            }),
            Command(.search) { [weak self] in
                guard let self else { return }
                view.window?.makeFirstResponder(toolbar.searchField)
            },
        ]
    }

    // MARK: Elsewhere

    func openCommands() -> [Command] {
        let folder = URL(fileURLWithPath: repositoryPath, isDirectory: true)
        let name = (repositoryPath as NSString).lastPathComponent
        let settings = context.settings
        let terminal = ExternalApps.terminal(settings: settings)
        let editor = ExternalApps.editor(forRepository: repositoryPath, settings: settings)
        return [
            Command(.openTerminal, keywords: [terminal?.app.name].compactMap { $0 }, context: terminal.map { "\(name) · \($0.app.name)" }, disabledReason: terminal == nil ? LocalizedStringResource("command.openTerminal.notFound", defaultValue: "No terminal found", bundle: .module) : nil) {
                ExternalApps.openInTerminal(folder, settings: settings)
            },
            Self.chooseApp(.chooseTerminal, kind: .terminal, folder: folder, context: name, preferred: terminal, settings: settings),
            Command(.openEditor, keywords: [editor?.app.name].compactMap { $0 }, context: editor.map { "\(name) · \($0.app.name)" }, disabledReason: editor == nil ? LocalizedStringResource("command.openEditor.notFound", defaultValue: "No editor found", bundle: .module) : nil) {
                guard let editor else { return }
                ExternalApps.open(folder, in: editor.app, at: editor.url)
            },
            Self.chooseApp(.chooseEditor, kind: .editor, folder: folder, context: name, preferred: editor, settings: settings),
            Command(.revealInFinder, context: name) { ExternalApps.reveal([folder]) },
        ]
    }

    /// "Open in editor with…" and "Open in terminal with…": the apps checked in the settings, the default marked.
    static func chooseApp(_ spec: CommandSpec, kind: ExternalApps.Kind, folder: URL, context: String, preferred: ExternalApps.Choice?, settings: AppSettings) -> Command {
        let shown = ExternalApps.shown(kind, settings: settings)
        let none: LocalizedStringResource = kind == .editor ? LocalizedStringResource("command.openEditor.notFound", defaultValue: "No editor found", bundle: .module) : LocalizedStringResource("command.openTerminal.notFound", defaultValue: "No terminal found", bundle: .module)
        let placeholder: LocalizedStringResource = kind == .editor ? LocalizedStringResource("command.chooseEditor.searchPlaceholder", defaultValue: "Search editors", bundle: .module) : LocalizedStringResource("command.chooseTerminal.searchPlaceholder", defaultValue: "Search terminals", bundle: .module)
        let defaultMark = String(localized: "common.default", defaultValue: "Default", bundle: .module, comment: "Marks the default app in the list of editors or terminals.")
        var command = Command(spec, keywords: shown.map(\.app.name), context: context, disabledReason: shown.isEmpty ? none : nil, action: .choose(placeholder: placeholder) {
            shown.map { choice in
                Command(id: choice.app.bundleID, title: .verbatim(choice.app.name), glyph: .app(choice.url), context: choice.app.bundleID == preferred?.app.bundleID ? defaultMark : nil) {
                    ExternalApps.open(folder, in: choice.app, at: choice.url)
                }
            }
        })
        command.direct = shown.map { choice in
            let name = choice.app.name
            let title: LocalizedStringResource = kind == .editor ? LocalizedStringResource("command.openEditorIn.title", defaultValue: "Open in editor — \(name)", bundle: .module, comment: "A command bar entry that opens the repository in one named editor.") : LocalizedStringResource("command.openTerminalIn.title", defaultValue: "Open in terminal — \(name)", bundle: .module, comment: "A command bar entry that opens the repository in one named terminal.")
            return Command(id: "\(spec.id).\(choice.app.bundleID)", title: title, keywords: command.keywords.filter { !shown.map(\.app.name).contains($0) } + [name], glyph: .app(choice.url), scope: spec.scope, context: context) {
                ExternalApps.open(folder, in: choice.app, at: choice.url)
            }
        }
        return command
    }

    func copyCommands(_ state: RepositoryCommandState) -> [Command] {
        let pasteboard = context.app.pasteboard
        return [
            Command(.copyBranch, context: state.branch?.shortName, blocker: CommandRules.copyBranchName(state)) {
                if let branch = state.branch { pasteboard.copy(branch.shortName) }
            },
            Command(.copyHead, context: state.headSHA?.short, blocker: CommandRules.copyHead(state)) {
                if let sha = state.headSHA { pasteboard.copy(sha.rawValue) }
            },
        ]
    }
}
