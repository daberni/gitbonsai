import Foundation
import GitEngine

/// Where the message editor goes in place of a commit's subject and body.
@MainActor
package protocol MessageEditingHost: AnyObject {
    /// Puts an editor of `message` where the message of `commitID` is shown; nil when another commit is shown.
    func beginEditingMessage(of commitID: ObjectName, message: String) -> (any MessageEditor)?
    /// Puts the message back in place of the editor.
    func endEditingMessage()
    /// Says that the message cannot be edited now.
    func refuseEditing()
}

/// A commit message being edited in place, as `RewordUseCase` drives it.
@MainActor
package protocol MessageEditor: AnyObject {
    var message: String { get }
    /// The plan is ready; saving waits for it.
    var canSave: Bool { get set }
    var isSaving: Bool { get set }
    /// Whether Save may be pressed now: the plan is ready, nothing is being saved and the message has a subject and changed.
    var isSaveEnabled: Bool { get }
    /// The host still shows the editor; it drops it when the user moves on to another commit.
    var isShown: Bool { get }
    var onSave: (() -> Void)? { get set }
    var onCancel: (() -> Void)? { get set }
    func focus()
    /// What saving rewrites.
    func showNote(_ note: RewordUseCase.Note)
    /// Why the message cannot be saved.
    func showProblem(_ error: Error)
}

/// How saving an edited commit message ended, where it did not simply go through.
@MainActor
package protocol RewordDelegate: UseCaseDelegate {
    /// The rebase behind the reword stopped because `command` of its todo list failed; `output` is what git printed.
    func rewordDidStop(onFailedCommand command: String, output: String)
    func rewordDidFail(_ failure: ActionRunner.Failure)
}

/// Editing a commit's message in place.
/// Saving amends HEAD alone or runs an interactive rebase to move the commits and branches above. Undo stays in the status line.
@MainActor
package final class RewordUseCase {
    /// What saving an edited message rewrites besides the commit itself; the editor words it in one line.
    package struct Note: Equatable {
        package let commits: Int
        /// How many of them the upstream already has.
        package let published: Int
        package let upstream: String?
        /// Other branches on the rewritten commits, which move along.
        package let moving: [Ref]
        package let stagedStayOut: Bool
        package let autostash: Bool
    }

    private let context: RepositoryContext
    package weak var delegate: (any RewordDelegate)?
    /// Decides whether a commit's message can be edited.
    package let rebase: InteractiveRebaseUseCase
    private weak var host: MessageEditingHost?
    /// The editor while it is open.
    private var editor: (any MessageEditor)?
    private var commit: Commit?
    private var plan: RebasePlan?
    private var hint: PublishedRewrite?
    /// The commit was rewritten as `new`; the history keeps it selected across the reload that follows.
    package var onRewritten: ((_ old: ObjectName, _ new: ObjectName) -> Void)?
    /// Brings the commit into the detail before its message is edited there; the menu can start editing a commit that is not selected.
    package var reveal: ((Commit) -> Void)?
    /// The editor closed, saved or cancelled; after saving the refresh is done and the host shows whatever is selected now.
    package var onClosed: (() -> Void)?

    package init(context: RepositoryContext, host: MessageEditingHost, rebase: InteractiveRebaseUseCase) {
        self.context = context
        self.host = host
        self.rebase = rebase
    }

    package var isEditing: Bool { editor?.isShown == true }

    /// Turns the header of the shown commit into the editor; refused where the message cannot be edited.
    /// An editor the host dropped on navigation leaves its state behind; a new one starts without it.
    /// The delegate hears of the end once editing is refused, cancelled, or a save ended; a failed save leaves the editor open for another try.
    package func begin(_ commit: Commit) {
        guard let host else { return finish(.declined) }
        guard !isEditing, rebase.rewordAccess(for: commit) == .allowed else { return refuse(host) }
        reveal?(commit)
        resetState()
        guard let editor = host.beginEditingMessage(of: commit.id, message: commit.message) else { return refuse(host) }
        editor.onSave = { [weak self] in self?.save() }
        editor.onCancel = { [weak self] in self?.cancel() }
        self.editor = editor
        self.commit = commit
        editor.focus()
        Task { await prepare(commit, for: editor) }
    }

    func cancel() {
        guard let editor, !editor.isSaving else { return }
        self.editor = nil
        host?.endEditingMessage()
        onClosed?()
        finish(.declined)
    }

    private func refuse(_ host: MessageEditingHost) {
        host.refuseEditing()
        finish(.declined)
    }

    private func finish(_ outcome: UseCaseOutcome) {
        delegate?.useCaseDidFinish(outcome)
    }

    /// Plans the reword and says what it rewrites, once git has answered.
    private func prepare(_ commit: Commit, for editor: any MessageEditor) async {
        let worktree = context.worktree
        do {
            var plan = try await worktree.singleStepPlan(.reword(""), commit: commit.id)
            let hasLocalChanges = context.state.status?.entries.contains { !$0.isUntracked && !$0.isIgnored } ?? false
            let hasStaged = !(context.state.status?.staged.isEmpty ?? true)
            plan.autostash = !plan.rewordsHeadAlone && hasLocalChanges
            let published = await context.state.publishedRewrite(by: plan.base)
            guard editor === self.editor else { return }
            self.plan = plan
            hint = published
            editor.showNote(Note(commits: plan.steps.count, published: published?.count ?? 0, upstream: context.state.currentUpstream?.shortName, moving: plan.branches.values.flatMap { $0 }.sorted(), stagedStayOut: plan.rewordsHeadAlone && hasStaged, autostash: plan.autostash))
            editor.canSave = true
        } catch {
            guard editor === self.editor else { return }
            editor.showProblem(error)
        }
    }

    private func save() {
        guard let editor, let commit, let plan, editor.isSaveEnabled else { return }
        let message = editor.message
        let amend = plan.rewordsHeadAlone
        let command = amend ? "git commit --amend --only" : "git rebase -i (reword \(commit.shortID))"
        let notes = StatusLine.notes(command: .command(command), published: hint)
        editor.isSaving = true
        let worktree = context.worktree
        Task { [self] in
            do {
                // A soft reset takes the amend back and leaves what is staged as it is; a rebase leaves its own undo record.
                let undo: UndoScope? = amend ? .reset(.soft) : nil
                let outcome: InteractiveRebaseOutcome = try await context.write(undo: undo, operation: command) {
                    if let blocker = CommandRules.movingHead(operation: await worktree.operationInProgress()?.kind) { throw blocker }
                    if amend {
                        return .finished(firstCommit: try await worktree.amendMessage(message, of: commit.id))
                    }
                    var plan = plan
                    plan.messages[commit.id] = message
                    return try await worktree.startInteractiveRebase(plan)
                }
                var ended = UseCaseOutcome.succeeded
                switch outcome {
                case let .finished(rewritten):
                    if let rewritten { onRewritten?(commit.id, rewritten) }
                    await context.refresh(notes: notes)
                case let .stopped(progress, output):
                    await context.refresh(notes: notes)
                    // A conflict is a state of the operation in progress; only a failed command is worth a message.
                    if case let .exec(command)? = progress.stop {
                        delegate?.rewordDidStop(onFailedCommand: command, output: output)
                        ended = .failed
                    }
                }
                close(editor)
                finish(ended)
            } catch {
                // Nothing was rewritten: the editor stays with the text for another try.
                editor.isSaving = false
                await context.refresh()
                delegate?.rewordDidFail(.failed(error, retryStashed: nil))
                finish(.failed)
            }
        }
    }

    /// A save that outlived its editor, because the user moved on and began editing another commit, leaves the newer editor's state alone.
    private func close(_ saved: any MessageEditor) {
        guard saved === editor else { return }
        resetState()
        onClosed?()
    }

    private func resetState() {
        editor = nil
        commit = nil
        plan = nil
        hint = nil
    }
}

private extension RebasePlan {
    /// A one-commit plan at HEAD without another branch that would have to move along.
    var rewordsHeadAlone: Bool { !movesBase && steps.count == 1 && branches.isEmpty }
}
