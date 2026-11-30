import Foundation
import GitEngine

/// Where the message editor goes in place of a commit's subject and body; the detail panel.
@MainActor
protocol MessageEditingHost: AnyObject {
    /// Puts an editor of `message` where the message of `commitID` is shown; nil when another commit is shown.
    func beginEditingMessage(of commitID: ObjectName, message: String) -> (any MessageEditor)?
    /// Puts the message back in place of the editor.
    func endEditingMessage()
    /// Says, with a beep, that the message cannot be edited now.
    func refuseEditing()
}

/// A commit message being edited in place, as `RewordUseCase` drives it. `CommitMessageEditor` is the one in the detail panel.
@MainActor
protocol MessageEditor: AnyObject {
    var message: String { get }
    /// The plan is ready; saving waits for it.
    var canSave: Bool { get set }
    var isSaving: Bool { get set }
    /// Whether Save may be pressed now: the plan is ready, nothing is being saved and the message has a subject and changed.
    var isSaveEnabled: Bool { get }
    /// The panel still shows the editor; it drops it when the user moves on to another commit.
    var isShown: Bool { get }
    var onSave: (() -> Void)? { get set }
    var onCancel: (() -> Void)? { get set }
    func focus()
    /// What saving rewrites, or why it cannot.
    func showNote(_ text: RefString)
}

/// Editing a commit's message in place in the detail panel, from the commit menu, a double click on the subject, the pencil or ⌘E.
/// Saving rewords through `Repository.reword`: HEAD alone by `git commit --amend --only`, anything else by the one-step interactive rebase. Undo stays in the status line.
@MainActor
final class RewordUseCase {
    private let viewModel: RepositoryViewModel
    private let prompter: any Prompting
    private let access: (Commit) -> InteractiveRebaseUseCase.RewordAccess?
    private weak var host: MessageEditingHost?
    /// The editor while it is open.
    private(set) var editor: (any MessageEditor)?
    private var commit: Commit?
    private var plan: RebasePlan?
    private var hint: RefString?
    /// The commit was rewritten as `new`; the history keeps it selected across the reload that follows.
    var onRewritten: ((_ old: ObjectName, _ new: ObjectName) -> Void)?
    /// The editor closed, saved or cancelled; after saving the refresh is done and the panel shows whatever is selected now.
    var onClosed: (() -> Void)?

    init(context: RepositoryContext, host: MessageEditingHost, access: @escaping (Commit) -> InteractiveRebaseUseCase.RewordAccess?) {
        viewModel = context.model
        prompter = context.prompter
        self.host = host
        self.access = access
    }

    var isEditing: Bool { editor?.isShown == true }

    /// Turns the header of the shown commit into the editor; refused with a beep where the commit menu disables the entry.
    /// An editor the panel dropped on navigation leaves its state behind; a new one starts without it.
    func begin(_ commit: Commit) {
        guard let host else { return }
        guard !isEditing, access(commit) == .allowed else { return host.refuseEditing() }
        resetState()
        guard let editor = host.beginEditingMessage(of: commit.id, message: commit.message) else { return host.refuseEditing() }
        editor.onSave = { [weak self] in self?.save() }
        editor.onCancel = { [weak self] in self?.cancel() }
        self.editor = editor
        self.commit = commit
        plan = nil
        editor.focus()
        Task { await prepare(commit, for: editor) }
    }

    func cancel() {
        guard let editor, !editor.isSaving else { return }
        self.editor = nil
        host?.endEditingMessage()
        onClosed?()
    }

    /// Plans the reword and says what it rewrites, once git has answered.
    private func prepare(_ commit: Commit, for editor: any MessageEditor) async {
        let worktree = viewModel.worktree
        do {
            var plan = try await worktree.singleStepPlan(.reword(""), commit: commit.id)
            let hasLocalChanges = viewModel.status?.entries.contains { !$0.isUntracked && !$0.isIgnored } ?? false
            let hasStaged = !(viewModel.status?.staged.isEmpty ?? true)
            plan.autostash = !plan.rewordsHeadAlone && hasLocalChanges
            let published = await worktree.publishedCommitCount(rewrittenBy: plan.base)
            guard editor === self.editor else { return }
            self.plan = plan
            hint = CommitActions.publishedHint(published, upstream: viewModel.currentUpstream?.shortName)
            editor.showNote(Self.note(plan, published: published, upstream: viewModel.currentUpstream?.shortName, hasStaged: hasStaged))
            editor.canSave = true
        } catch {
            guard editor === self.editor else { return }
            let reason = (error as? RebasePlanError).map(InteractiveRebaseUseCase.describe) ?? "\(error)"
            editor.showNote(RefString(verbatim: reason))
        }
    }

    /// "Rewrites 3 commits · 3 already on origin/develop", with what happens to uncommitted changes and branches that move along.
    static func note(_ plan: RebasePlan, published: Int, upstream: String?, hasStaged: Bool) -> RefString {
        var parts: [LocalizedStringResource] = [LocalizedStringResource("commit.reword.rewrites", defaultValue: "Rewrites \(plan.steps.count) commits", bundle: .module)]
        if published > 0 {
            parts.append(upstream.map { LocalizedStringResource("commit.reword.alreadyOnRemote", defaultValue: "\(published) already on \(Pill(text: $0, kind: .remoteBranch))", bundle: .module) } ?? LocalizedStringResource("commit.reword.alreadyOnUpstream", defaultValue: "\(published) already on the upstream", bundle: .module))
        }
        let moving = plan.branches.values.flatMap { $0 }.sorted()
        if !moving.isEmpty { parts.append(LocalizedStringResource("commit.reword.alsoMoves", defaultValue: "also moves \(moving.map(\.pill.marked).joined(separator: ", "))", bundle: .module)) }
        if plan.rewordsHeadAlone, hasStaged { parts.append(LocalizedStringResource("commit.reword.stagedStayOut", defaultValue: "staged changes stay out (--only)", bundle: .module)) }
        if plan.autostash { parts.append(LocalizedStringResource("commit.reword.autostash", defaultValue: "local changes are set aside (--autostash)", bundle: .module)) }
        return RefString(marked: parts.map(\.marked).joined(separator: " · "))
    }

    private func save() {
        guard let editor, let commit, let plan, editor.isSaveEnabled else { return }
        let message = editor.message
        let command = plan.rewordsHeadAlone ? "git commit --amend --only" : "git rebase -i (reword \(commit.shortID))"
        let note = CommitActions.note(command, hint)
        editor.isSaving = true
        let worktree = viewModel.worktree
        Task { [weak self] in
            guard let self else { return }
            do {
                switch try await viewModel.write(operation: command, { try await worktree.reword(plan, message: message) }) {
                case let .finished(rewritten):
                    if let rewritten { onRewritten?(commit.id, rewritten) }
                    await viewModel.refresh(note: note)
                case let .stopped(progress, output):
                    await viewModel.refresh(note: note)
                    // A conflict is a state the banner shows; only a failed command is worth a message.
                    if case let .exec(command)? = progress.stop {
                        prompter.report(GitError(arguments: ["rebase"], exitCode: 1, stderr: output), title: LocalizedStringResource("failure.rebase.execStopped", defaultValue: "“\(command)” failed, rebase stopped", bundle: .module))
                    }
                }
                finish(editor)
            } catch {
                // Nothing was rewritten: the editor stays with the text for another try.
                editor.isSaving = false
                await viewModel.refresh(note: nil)
                let planError = error as? RebasePlanError
                prompter.report(planError.map { GitError(arguments: [], exitCode: 0, stderr: InteractiveRebaseUseCase.describe($0)) } ?? error, title: LocalizedStringResource("failure.reword.failed", defaultValue: "Couldn’t Change Message", bundle: .module))
            }
        }
    }

    /// A save that outlived its editor, because the user moved on and began editing another commit, leaves the newer editor's state alone.
    private func finish(_ saved: any MessageEditor) {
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
