import Foundation
import GitEngine

/// The commit form as `CommitUseCase` drives it: what is typed and ticked, what the button shows, and the presses it reports. `CommitFormView` is the one below the detail panel.
@MainActor
protocol CommitForm: AnyObject {
    var subjectText: String { get set }
    var bodyText: String { get set }
    var isAmend: Bool { get set }
    var isSignOff: Bool { get }
    /// The button commits everything while ⇧ is held.
    var isShiftHeld: Bool { get }
    var onEdit: (() -> Void)? { get set }
    var onAmendChanged: ((Bool) -> Void)? { get set }
    var onCommit: (() -> Void)? { get set }
    var onAmendCommit: (() -> Void)? { get set }
    var onCommitAll: (() -> Void)? { get set }
    var onShiftChanged: (() -> Void)? { get set }
    func show(signing: String?, canCommit: Bool, buttonTitle: LocalizedStringResource)
}

/// Runs the commit form: what the button may do, amend with the last message, the template, co-authors and sign-off, the commit itself and what follows it.
@MainActor
final class CommitUseCase {
    let form: any CommitForm

    private let viewModel: RepositoryViewModel
    private var stagedCount = 0
    /// Staged, unstaged and untracked files, for commit all.
    private var changeCount = 0
    private var conflictCount = 0
    private var signing: String?
    /// The text typed before amend was switched on, put back when it is switched off again.
    private var draft: (subject: String, body: String)?
    private var amendedMessage = ""
    /// From the first ⌘⏎ until the refresh after it, including the check whether HEAD is pushed and its alert, so a second press never commits twice.
    private var isCommitting = false
    /// Counts amend switches, so the last message that arrives after amend was switched off again, or on anew, is dropped.
    private var amendToggles = 0
    /// The body `commit.template` prefills into an empty form.
    private var template: String?

    private let prompter: any Prompting

    init(context: RepositoryContext, form: any CommitForm) {
        self.form = form
        viewModel = context.model
        prompter = context.prompter
        form.onEdit = { [weak self] in self?.updateButton() }
        form.onAmendChanged = { [weak self] on in self?.amendChanged(on) }
        form.onCommit = { [weak self] in self?.commit(amend: self?.form.isAmend ?? false) }
        form.onAmendCommit = { [weak self] in self?.commit(amend: true) }
        form.onCommitAll = { [weak self] in self?.commitAll() }
        form.onShiftChanged = { [weak self] in self?.updateButton() }
        Task { [weak self] in
            guard let self else { return }
            signing = await viewModel.worktree.signingFormat()
            template = await viewModel.worktree.commitTemplate()
            applyTemplate()
            updateButton()
        }
    }

    func update(status: RepositoryStatus?) {
        stagedCount = status?.staged.count ?? 0
        conflictCount = status?.conflicted.count ?? 0
        changeCount = stagedCount + (status?.unstaged.count ?? 0) + conflictCount
        updateButton()
    }

    private var message: String {
        let subject = form.subjectText.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = form.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? subject : subject + "\n\n" + body
    }

    /// Commit needs a subject and something staged; amend needs a subject and either staged changes or a changed message.
    private func canCommit(amend: Bool) -> Bool {
        guard !isCommitting, !form.subjectText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return amend ? stagedCount > 0 || message != amendedMessage || form.isSignOff : stagedCount > 0
    }

    /// Commit all needs a subject and any change, but no unresolved conflict: staging would mark it resolved.
    private var canCommitAll: Bool {
        guard !isCommitting, !form.subjectText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return changeCount > 0 && conflictCount == 0
    }

    /// The template goes into the body only while the form is empty, so it never replaces what was typed.
    private func applyTemplate() {
        guard let template, !form.isAmend, form.subjectText.isEmpty, form.bodyText.isEmpty else { return }
        form.bodyText = template
    }

    private func updateButton() {
        if form.isAmend {
            form.show(signing: signing, canCommit: canCommit(amend: true), buttonTitle: LocalizedStringResource("commit.form.amend", defaultValue: "Amend", bundle: .module, comment: "Button that amends the last commit."))
        } else if form.isShiftHeld {
            form.show(signing: signing, canCommit: canCommitAll, buttonTitle: LocalizedStringResource("commit.form.commitAll", defaultValue: "Commit All", bundle: .module, comment: "The commit button while Shift is held: stages every change and commits."))
        } else {
            form.show(signing: signing, canCommit: canCommit(amend: false), buttonTitle: LocalizedStringResource("commit.form.commit", defaultValue: "Commit", bundle: .module, comment: "Button that commits."))
        }
    }

    /// Ticks amend and loads the last message, for an edit stop of an interactive rebase.
    func beginAmend() {
        guard !form.isAmend else { return }
        form.isAmend = true
        amendChanged(true)
    }

    private func amendChanged(_ on: Bool) {
        amendToggles += 1
        let toggle = amendToggles
        if on {
            draft = (form.subjectText, form.bodyText)
            Task { [weak self] in
                guard let self else { return }
                let last = await viewModel.worktree.lastCommitMessage() ?? ""
                guard toggle == amendToggles else { return }
                amendedMessage = last
                let parts = last.components(separatedBy: "\n")
                form.subjectText = parts.first ?? ""
                form.bodyText = parts.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                updateButton()
            }
        } else {
            form.subjectText = draft?.subject ?? ""
            form.bodyText = draft?.body ?? ""
            draft = nil
            updateButton()
        }
    }

    private func commit(amend: Bool) {
        guard canCommit(amend: amend) else { return }
        run(amend: amend)
    }

    private func commitAll() {
        guard canCommitAll else { return }
        run(amend: false, all: true)
    }

    private func run(amend: Bool, all: Bool = false) {
        let message = message
        let signOff = form.isSignOff
        let worktree = viewModel.worktree
        let model = viewModel
        isCommitting = true
        updateButton()
        Task { [weak self] in
            do {
                if all {
                    try await model.write(operation: "git commit -a") { try await worktree.commitAll(message: message, trailers: [], signOff: signOff) }
                } else {
                    // An amend runs without asking, also when the commit is pushed: the status line's Undo resets softly to the commit before.
                    let scope: UndoScope? = amend ? .reset(.soft) : nil
                    try await model.write(undo: scope, operation: amend ? "git commit --amend" : "git commit") { try await worktree.commit(message: message, amend: amend, trailers: [], signOff: signOff) }
                }
                self?.clear()
            } catch {
                let title = amend ? LocalizedStringResource("failure.commit.amendFailed", defaultValue: "Amend failed", bundle: .module) : LocalizedStringResource("failure.commit.failed", defaultValue: "Commit failed", bundle: .module)
                self?.prompter.report(error, title: title)
            }
            self?.isCommitting = false
            await self?.viewModel.refresh(note: nil)
            self?.updateButton()
        }
    }

    private func clear() {
        form.subjectText = ""
        form.bodyText = ""
        form.isAmend = false
        draft = nil
        amendedMessage = ""
        applyTemplate()
    }
}
