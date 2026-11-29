import AppKit
import GitEngine

/// What one action runs in: the worktree its write goes to, the tab's write gate with its undo point, and the refresh afterwards. `RepositoryViewModel` provides it for its tab.
@MainActor
protocol ActionContext: AnyObject, Sendable {
    var worktree: Worktree { get }
    func write<T>(undo scope: UndoScope?, operation: String, _ body: () async throws -> T) async throws -> T
    func refresh(note: String?, focus: RepositoryViewModel.Focus) async
}

/// The usual way a panel, menu or toolbar action writes: through the tab's write gate, then a refresh, and a failure reported with git's message, a stop on conflicts sent to the conflict view and local changes in the way offered to be stashed.
/// A use case whose write returns more than success or failure calls `RepositoryViewModel.write` itself and tells the user its own way.
@MainActor
struct ActionRunner {
    let context: any ActionContext
    let prompter: any Prompting

    /// The tab is refreshed after a failure too: a conflicting apply or pop has changed the working tree.
    /// When local changes stopped the command before it changed anything, the failure offers to stash them, run it again and bring them back.
    /// `focus` is the history's selection after a successful run. `undo` names what a local operation may move, so the status line can offer to undo it.
    func run(failure: LocalizedStringResource, conflict: ConflictStop? = nil, note: String, focus: RepositoryViewModel.Focus = .keepSelection, undo: UndoScope? = nil, then: (() -> Void)? = nil, _ operation: @escaping @Sendable (Worktree) async throws -> Void) {
        Task {
            await perform(failure: failure, conflict: conflict, note: note, focus: focus, undo: undo, then: then, operation)
            then?()
        }
    }

    /// `run` for a caller that waits for the outcome: returns the error so it can offer a way out, such as force; `report` false leaves telling the user to that caller.
    /// `then` runs after a retry with the changes stashed, which ends after this call.
    @discardableResult
    func perform(failure: LocalizedStringResource, conflict: ConflictStop? = nil, note: String, focus: RepositoryViewModel.Focus = .keepSelection, report: Bool = true, undo: UndoScope? = nil, then: (() -> Void)? = nil, _ operation: @escaping @Sendable (Worktree) async throws -> Void) async -> Error? {
        let worktree = context.worktree
        do {
            try await context.write(undo: undo, operation: note) { try await operation(worktree) }
            await context.refresh(note: note, focus: focus)
            return nil
        } catch {
            await context.refresh(note: nil, focus: .keepSelection)
            if report { await self.report(error, failure: failure, conflict: conflict, note: note, undo: undo, then: then, in: worktree, operation) }
            return error
        }
    }

    /// Tells the user about a failed run: a stop on conflicts goes to the conflict view, and local changes in the way offer to stash them and try again.
    private func report(_ error: Error, failure: LocalizedStringResource, conflict: ConflictStop?, note: String, undo: UndoScope?, then: (() -> Void)?, in worktree: Worktree, _ operation: @escaping @Sendable (Worktree) async throws -> Void) async {
        let retry = GitFailureText.isBlockedByLocalChanges(error) ? [stashAndRetry(failure: failure, conflict: conflict, note: note, undo: undo, then: then, operation)] : []
        await prompter.reportUnlessStopped(error, title: failure, stop: conflict, actions: retry, in: worktree)
    }

    /// Runs the operation again with the local changes set aside. If they conflict on the way back, the working directory shows the conflicts and the stash stays; if the operation stops on conflicts itself, they wait in the stash.
    func stashAndRetry(failure: LocalizedStringResource, conflict: ConflictStop?, note: String, undo: UndoScope?, then: (() -> Void)?, _ operation: @escaping @Sendable (Worktree) async throws -> Void) -> FailureAction {
        let message = String(localized: "stash.message.before", defaultValue: "GitBonsai: before \(note)", bundle: .module, comment: "Message of the stash that carries local changes past a command; the argument is the git command.")
        let prompter = prompter
        let carried = String(localized: "stash.message.carriedAlong", defaultValue: "\(note) · local changes carried along in a stash", bundle: .module, comment: "Status line after a command ran with the local changes stashed around it; the argument is the git command.")
        return FailureAction(title: LocalizedStringResource("failure.action.stashAndRetry", defaultValue: "Stash changes and try again", bundle: .module)) {
            run(failure: failure, conflict: conflict, note: carried, undo: undo, then: then) { worktree in
                let conflicted = try await worktree.withLocalChangesStashed(message: message) { try await operation(worktree) }
                if conflicted { await prompter.reportConflictingReturn(of: message, in: worktree) }
            }
        }
    }

    /// Runs a write that git may refuse for a reason the user can override, such as an unmerged branch or a worktree with changes: on that refusal it asks with `question`, then runs the forced variant.
    /// Any other failure is reported as `perform` reports it. True when the write went through.
    @discardableResult
    func performOrForce(failure: LocalizedStringResource, note: String, forcedNote: String, undo: UndoScope? = nil, refusedBecause refusal: GitError.Kind, question: ForceQuestion, _ operation: @escaping @Sendable (Worktree, _ force: Bool) async throws -> Void) async -> Bool {
        let worktree = context.worktree
        let unforced: @Sendable (Worktree) async throws -> Void = { try await operation($0, false) }
        guard let error = await perform(failure: failure, note: note, report: false, undo: undo, unforced) else { return true }
        guard (error as? GitError)?.kind == refusal else {
            await report(error, failure: failure, conflict: nil, note: note, undo: undo, then: nil, in: worktree, unforced)
            return false
        }
        guard await confirm(question.title, names: question.names, info: question.info, button: question.button) else { return false }
        return await perform(failure: failure, note: forcedNote, undo: undo) { try await operation($0, true) } == nil
    }

    /// What `performOrForce` asks before it overrides git's refusal; the button is destructive.
    struct ForceQuestion {
        let title: LocalizedStringResource
        let names: RefString
        var info: LocalizedStringResource?
        let button: LocalizedStringResource
    }

    /// A question with a confirm button and Cancel; `destructive` marks the confirm button red. `names` are the refs it acts on, shown as full pills between the short title and `info`.
    func confirm(_ title: LocalizedStringResource, names: RefString? = nil, info: LocalizedStringResource? = nil, button: LocalizedStringResource, destructive: Bool = true, style: NSAlert.Style = .warning) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = style
        if let names { alert.setConfirmation(title, names: names, info: info.map(RefString.init) ?? RefString(verbatim: "")) } else { alert.setText(RefString(title), info: info.map(RefString.init) ?? RefString(verbatim: "")) }
        alert.addButton(withTitle: button.text)
        alert.addButton(withTitle: String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module))
        alert.buttons.first?.hasDestructiveAction = destructive
        return await prompter.confirm(alert)
    }
}
