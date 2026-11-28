import AppKit
import GitEngine

/// The commit section of the history menus beyond checking out, and running its actions with the questions they raise.
/// Checkouts stay with `CheckoutUseCase`; `MenuBuilder` puts the sections together.
@MainActor
final class CommitActions {
    private let prompter: any Prompting
    private let pasteboard: Pasteboard
    let interactiveRebase: InteractiveRebaseUseCase
    let squash: SquashUseCase
    /// The one-click and interactive rebase onto a commit, shared with the branch menus.
    lazy var rebaseOnto = RebaseOntoUseCase(viewModel: viewModel, interactive: interactiveRebase) { [weak self] note, operation in
        self?.runOperation(failure: LocalizedStringResource("failure.rebase.failed", defaultValue: "Rebase failed", bundle: .module), conflict: .operation(.rebase), note: note, endsRebase: true, undo: .head, operation)
    }
    private let viewModel: GraphViewModel
    /// Opens the New Branch sheet starting at a commit.
    var onNewBranch: ((CreateBranchUseCase.Start) -> Void)?
    /// Shows the comparison of a commit with the working directory.
    var onCompareWithWorkingDirectory: ((Commit) -> Void)?
    /// A rebase started here finished without stopping; the tab selects HEAD and leaves any open diff.
    var onRebaseEnded: (() -> Void)? {
        didSet { interactiveRebase.onEnded = onRebaseEnded }
    }


    init(context: RepositoryContext) {
        viewModel = context.model
        prompter = context.prompter
        pasteboard = context.app.pasteboard
        interactiveRebase = InteractiveRebaseUseCase(context: context)
        squash = SquashUseCase(context: context, interactiveRebase: interactiveRebase)
    }

    /// The commit section of the history menus beyond its checkout; `worktreeForBranch` replaces Create Worktree…'s own form with the branch's; `moveHere` is the fast-forward of the current branch to this commit, when a branch pill does not already offer it.
    func sections(for commit: Commit, moveHere: MenuEntry?, worktreeForBranch: (() -> Void)? = nil) -> MenuSections {
        let rewrite = interactiveRebase.entries(for: commit).map(\.movingHead)
        var sections = MenuSections()
        sections.integrate = integrateItems(commit, moveHere: moveHere)
        let create = createEntries(for: commit)
        let worktree = MenuEntry(LocalizedStringResource("commit.menu.createWorktree", defaultValue: "Create Worktree…", bundle: .module)) { [weak self] in if let worktreeForBranch { worktreeForBranch() } else { self?.createWorktree(from: commit) } }
        sections.create = Array(create.prefix(1)) + [worktree] + create.dropFirst()
        // Edit Message and Move up/down change the commit; Drop Commit removes it.
        sections.change = Array(rewrite.dropLast())
        sections.remove = Array(rewrite.suffix(1))
        sections.copy = [.copySHA(commit.id, to: pasteboard)]
        // The working directory row, which the comparison selects, exists only while there are changes.
        if viewModel.kinds.contains(.wip) {
            sections.copy.insert(MenuEntry(LocalizedStringResource("commit.menu.compareWithWorkingDirectory", defaultValue: "Compare with Working Directory", bundle: .module)) { [weak self] in self?.onCompareWithWorkingDirectory?(commit) }, at: 0)
        }
        // A merge has no patch of its own; format-patch writes nothing for it.
        if commit.parents.count <= 1 {
            sections.copy.append(MenuEntry(LocalizedStringResource("commit.menu.savePatch", defaultValue: "Save Patch…", bundle: .module)) { [weak self] in self?.savePatch(commit) })
        }
        return sections
    }

    // MARK: Menu

    /// Create Branch…, Create Tag… and Create annotated Tag… at the commit.
    private func createEntries(for commit: Commit) -> [MenuEntry] {
        createEntries(newBranch: { [weak self] in self?.onNewBranch?(.commit(commit)) }, tag: { [weak self] annotated in self?.createTag(at: commit.id.revision, named: RefLabel.commit(commit.id), subject: commit.subject, annotated: annotated) })
    }

    /// The same entries for the sidebar's branch menus, starting at the ref itself: `git branch <new> <ref>`, `git tag <name> <ref>`.
    func createEntries(at ref: Ref) -> [MenuEntry] {
        createEntries(newBranch: { [weak self] in self?.onNewBranch?(.ref(ref.name)) }, tag: { [weak self] annotated in self?.createTag(at: Revision(ref.name), named: RefMenus.pillName(of: ref), subject: nil, annotated: annotated) })
    }

    private func createEntries(newBranch: @escaping @MainActor () -> Void, tag: @escaping @MainActor (_ annotated: Bool) -> Void) -> [MenuEntry] {
        [
            MenuEntry(LocalizedStringResource("commit.menu.createBranch", defaultValue: "Create Branch…", bundle: .module), action: newBranch),
            MenuEntry(LocalizedStringResource("commit.menu.createTag", defaultValue: "Create Tag…", bundle: .module)) { tag(false) },
            MenuEntry(LocalizedStringResource("commit.menu.createAnnotatedTag", defaultValue: "Create annotated Tag…", bundle: .module)) { tag(true) },
        ]
    }

    /// Entries that move the current branch are left out in detached HEAD, and where git would have nothing to do.
    private func integrateItems(_ commit: Commit, moveHere: MenuEntry?) -> [MenuEntry] {
        var items: [MenuEntry] = moveHere.map { [$0] } ?? []
        guard let branch = viewModel.currentBranch else { return items }
        let isHead = commit.id == viewModel.headSHA
        let inBranch = viewModel.isReachableFromHead(commit.id)
        items += rebaseOnto.entries(branch: branch, commit: commit)
        if !inBranch {
            items.append(MenuEntry(LocalizedStringResource("commit.menu.cherryPick", defaultValue: "Cherry-Pick onto \(RefLabel.branch(branch))", bundle: .module)) { [weak self] in self?.cherryPick(commit) }.movingHead)
        }
        if !isHead {
            let modes: [(ResetMode, LocalizedStringResource)] = [(.soft, LocalizedStringResource("commit.menu.resetSoft", defaultValue: "Soft – keep changes staged", bundle: .module)), (.mixed, LocalizedStringResource("commit.menu.resetMixed", defaultValue: "Mixed – keep changes in working directory", bundle: .module)), (.hard, LocalizedStringResource("commit.menu.resetHard", defaultValue: "Hard – discard changes…", bundle: .module))]
            let entries = modes.map { mode, title in MenuEntry(title) { [weak self] in self?.reset(branch, to: commit, mode: mode) } }
            items.append(MenuEntry(LocalizedStringResource("commit.menu.reset", defaultValue: "Reset \(RefLabel.branch(branch)) to here", bundle: .module), submenu: [entries]).movingHead)
        }
        if inBranch {
            items.append(MenuEntry(LocalizedStringResource("commit.menu.revert", defaultValue: "Revert Commit", bundle: .module)) { [weak self] in self?.revert(commit) }.movingHead)
        }
        return items
    }

    // MARK: Actions

    private func createWorktree(from commit: Commit) {
        let form = ActionForm(title: LocalizedStringResource("commit.createWorktree.title", defaultValue: "Create Worktree from \(RefLabel.commit(commit.id))", bundle: .module), info: LocalizedStringResource("commit.createWorktree.info", defaultValue: "Without a branch name it stays detached.", bundle: .module), confirm: LocalizedStringResource("common.create", defaultValue: "Create", bundle: .module))
        form.addFolderField(key: "path", label: LocalizedStringResource("common.folder", defaultValue: "Folder", bundle: .module), value: defaultWorktreePath(for: commit))
        form.addField(key: "branch", label: LocalizedStringResource("commit.createWorktree.branch", defaultValue: "New branch (optional)", bundle: .module), required: false)
        Task {
            guard let values = await prompter.ask(form), let folder = values.value("path") else { return }
            let path = (folder as NSString).expandingTildeInPath
            let branch = values.value("branch").map(RefName.localBranch)
            run(failure: LocalizedStringResource("failure.worktree.notCreated", defaultValue: "Worktree not created", bundle: .module), note: "git worktree add") { try await $0.addWorktree(at: path, revision: commit.id.revision, newBranch: branch) }
        }
    }

    private func cherryPick(_ commit: Commit) {
        run(failure: LocalizedStringResource("failure.cherryPick.failed", defaultValue: "Cherry-pick failed", bundle: .module), conflict: .operation(.cherryPick), note: "git cherry-pick", undo: .head) { try await $0.cherryPick(commit) }
    }

    /// A merge is reverted against its first parent: the branch merged into stays, the merged-in branch's changes are undone.
    private func revert(_ commit: Commit) {
        run(failure: LocalizedStringResource("failure.revert.failed", defaultValue: "Revert failed", bundle: .module), conflict: .operation(.revert), note: commit.parents.count > 1 ? "git revert -m 1" : "git revert", undo: .head) { try await $0.revert(commit) }
    }

    private func reset(_ branch: RefName, to commit: Commit, mode: ResetMode) {
        Task {
            let hint = await publishedHint(rewrittenBy: commit.id)
            // Only a hard reset over uncommitted changes asks: those are lost for good. Everything else can be undone; published commits only get the hint.
            let trackedChanges = viewModel.status?.entries.contains { !$0.isUntracked && ($0.isStaged || $0.worktreeState != .unmodified) } ?? true
            if mode == .hard, trackedChanges {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.setConfirmation(LocalizedStringResource("commit.reset.title", defaultValue: "Reset Branch and discard Changes?", bundle: .module), names: RefString(marked: RefLabel.branch(branch) + " → " + RefLabel.commit(commit.id)), info: hint ?? RefString(verbatim: ""))
                alert.addButton(withTitle: String(localized: "common.reset", defaultValue: "Reset", bundle: .module, comment: "Button that resets a branch."))
                alert.addButton(withTitle: String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module))
                alert.buttons.first?.hasDestructiveAction = true
                guard await prompter.confirm(alert) else { return }
            }
            run(failure: LocalizedStringResource("failure.reset.failed", defaultValue: "Reset failed", bundle: .module), note: Self.note("git reset --\(mode.rawValue)", hint), undo: .reset(mode)) { try await $0.resetCurrentBranch(to: commit.id, mode: mode) }
        }
    }

    private func savePatch(_ commit: Commit) {
        let repository = viewModel.repository
        Task {
            guard let url = await prompter.saveLocation(title: LocalizedStringResource("commit.savePatch.panelTitle", defaultValue: "Save Commit as Patch", bundle: .module), suggestedName: Self.patchName(for: commit)) else { return }
            do {
                try await repository.patch(of: commit.id).write(to: url)
            } catch {
                prompter.report(error, title: LocalizedStringResource("failure.patch.notSaved", defaultValue: "Patch not saved", bundle: .module))
            }
        }
    }

    /// `revision` is a commit or a ref; `name` is how the form shows it, `subject` the commit's subject when known.
    private func createTag(at revision: Revision, named name: String, subject: String?, annotated: Bool) {
        let title: LocalizedStringResource = annotated ? LocalizedStringResource("commit.createTag.annotatedTitle", defaultValue: "Create annotated Tag at \(name)", bundle: .module) : LocalizedStringResource("commit.createTag.title", defaultValue: "Create Tag at \(name)", bundle: .module)
        let form = ActionForm(title: title, info: subject.map { .verbatim($0) }, confirm: LocalizedStringResource("common.create", defaultValue: "Create", bundle: .module))
        form.addField(key: "name", label: LocalizedStringResource("common.name", defaultValue: "Name", bundle: .module), placeholder: "v1.0")
        if annotated { form.addMessage(label: LocalizedStringResource("commit.createTag.message", defaultValue: "Message", bundle: .module)) }
        Task {
            guard let values = await prompter.ask(form), let name = values.value("name") else { return }
            let message = annotated ? values.text[ActionForm.messageKey] : nil
            run(failure: LocalizedStringResource("failure.tag.notCreated", defaultValue: "Tag not created", bundle: .module), note: annotated ? "git tag -a" : "git tag") { try await $0.createTag(.tag(name), at: revision, message: message) }
        }
    }

    // MARK: Running

    /// Runs one git write and refreshes the tab, also after a failure: a stopped cherry-pick, revert or rebase has changed the repository.
    private func run(failure: LocalizedStringResource, conflict: ConflictStop? = nil, note: String, undo: UndoScope? = nil, _ operation: @escaping @Sendable (Repository) async throws -> Void) {
        runOperation(failure: failure, conflict: conflict, note: note, endsRebase: false, undo: undo) { repository in
            try await operation(repository)
            return nil
        }
    }

    /// Runs a rebase, cherry-pick or revert. Commits it left out as already applied show in a toast; a stop on conflicts is left to the banner, other failures are reported.
    /// A rebase that finished at once ends like one finished through the banner.
    /// `undo` names what the operation may move, so the status line can offer to undo it.
    private func runOperation(failure: LocalizedStringResource, conflict: ConflictStop?, note: String, endsRebase: Bool, undo: UndoScope?, _ operation: @escaping @Sendable (Repository) async throws -> OperationReport?) {
        let repository = viewModel.repository
        Task {
            do {
                let report = try await viewModel.withUndoPoint(scope: undo, operation: note) { try await operation(repository) }
                await viewModel.refresh(note: note, focus: .followHead)
                if report?.localChangesConflicted == true {
                    await prompter.reportConflictingReturn(of: FastForwardUseCase.autostash, in: repository)
                } else if let toast = GitFailureText.toast(for: report) {
                    prompter.toast(toast)
                }
                if endsRebase { onRebaseEnded?() }
            } catch {
                let report = (error as? GitError).map { OperationReport(output: $0.stderr) }
                await viewModel.refresh(note: nil, focus: .followHead)
                if let toast = GitFailureText.toast(for: report) { prompter.toast(toast) }
                let retry = GitFailureText.isBlockedByLocalChanges(error) ? [stashAndRetry(failure: failure, conflict: conflict, note: note, endsRebase: endsRebase, undo: undo, operation)] : []
                await prompter.reportUnlessStopped(error, title: failure, stop: conflict, actions: retry, in: repository)
            }
        }
    }

    /// Runs the operation again with the local changes set aside and brought back afterwards; see `Repository.withLocalChangesStashed`.
    private func stashAndRetry(failure: LocalizedStringResource, conflict: ConflictStop?, note: String, endsRebase: Bool, undo: UndoScope?, _ operation: @escaping @Sendable (Repository) async throws -> OperationReport?) -> FailureAction {
        let message = String(localized: "stash.message.before", defaultValue: "GitBonsai: before \(note)", bundle: .module, comment: "Message of the stash that carries local changes past a command; the argument is the git command.")
        let prompter = prompter
        let carried = String(localized: "stash.message.carriedAlong", defaultValue: "\(note) · local changes carried along in a stash", bundle: .module, comment: "Status line after a command ran with the local changes stashed around it; the argument is the git command.")
        return FailureAction(title: LocalizedStringResource("failure.action.stashAndRetry", defaultValue: "Stash changes and try again", bundle: .module)) { [weak self] in
            self?.runOperation(failure: failure, conflict: conflict, note: carried, endsRebase: endsRebase, undo: undo) { repository in
                var report: OperationReport?
                let conflicted = try await repository.withLocalChangesStashed(message: message) { report = try await operation(repository) }
                if conflicted { await prompter.reportConflictingReturn(of: message, in: repository) }
                return report
            }
        }
    }

    /// "3 commits are already on origin/feature; push afterwards only with --force-with-lease", or nil when nothing rewritten from `commit` on is published.
    func publishedHint(rewrittenBy commit: ObjectID) async -> RefString? {
        Self.publishedHint(await viewModel.repository.publishedCommitCount(rewrittenBy: commit), upstream: viewModel.status?.branch.upstream)
    }

    static func publishedHint(_ count: Int, upstream: String?) -> RefString? {
        guard count > 0 else { return nil }
        guard let upstream else { return RefString(LocalizedStringResource("commit.rewrite.alreadyOnUpstream", defaultValue: "\(count) commits are already on the upstream; push afterwards only with --force-with-lease", bundle: .module)) }
        return RefString(LocalizedStringResource("commit.rewrite.alreadyOnRemote", defaultValue: "\(count) commits are already on \(RefLabel.remoteBranch(.remoteBranch(upstream))); push afterwards only with --force-with-lease", bundle: .module))
    }

    /// The status line's note: the command, and the hint when there is one.
    static func note(_ command: String, _ hint: RefString?) -> String {
        ([command] + [hint?.plain].compactMap { $0 }).joined(separator: " · ")
    }

    /// Next to the main worktree, named after the repository and the commit.
    private func defaultWorktreePath(for commit: Commit) -> String {
        let main = viewModel.worktrees.first { $0.worktree.isMain }?.worktree.path ?? viewModel.repository.path
        let parent = (main as NSString).deletingLastPathComponent
        return (parent as NSString).appendingPathComponent("\(viewModel.repositoryName)-\(commit.id.short)")
    }

    private static func patchName(for commit: Commit) -> String {
        let allowed = CharacterSet.alphanumerics
        let words = commit.subject.lowercased().unicodeScalars.split { !allowed.contains($0) }.map { String(String.UnicodeScalarView($0)) }
        let slug = words.joined(separator: "-").prefix(52)
        return slug.isEmpty ? "\(commit.id.short).patch" : "\(commit.id.short)-\(slug).patch"
    }
}

/// A menu item that runs a closure.
@MainActor
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    convenience init(_ title: LocalizedStringResource, handler: @escaping () -> Void) {
        self.init(RefString(title), handler: handler)
    }

    init(_ title: RefString, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title.plain, action: #selector(fire), keyEquivalent: "")
        target = self
        setTitle(title)
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}
