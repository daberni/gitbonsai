import Foundation
import GitBonsaiCore
import GitEngine

/// Keeps the AppKit draft and button in sync with the current repository and keyboard modifiers.
@MainActor
final class CommitFormController {
    let view = CommitFormView()
    private let model: RepositoryViewModel
    private let useCase: CommitUseCase
    private var signing: String?
    private var template: String?
    private var draft: (subject: String, body: String)?
    private var amendedMessage = ""
    /// The commit `amendedMessage` was read from.
    private var amendedHead: ObjectName?
    private var selectedOperation: CommitUseCase.Operation = .commit
    private var isCommitting = false
    /// Invalidates an outstanding HEAD message read when amend is toggled or the form is cleared.
    private var amendGeneration = 0

    init(model: RepositoryViewModel, useCase: CommitUseCase) {
        self.model = model
        self.useCase = useCase
        view.onEdit = { [weak self] in self?.updateButton() }
        view.onAmendChanged = { [weak self] isOn in self?.select(isOn ? .amend : .commit) }
        view.onCommit = { [weak self] in
            guard let self else { return }
            submit(buttonOperation)
        }
        view.onAmendCommit = { [weak self] in self?.submit(.amend) }
        view.onCommitAll = { [weak self] in self?.submit(.commitAll) }
        view.onShiftChanged = { [weak self] in self?.updateButton() }
        Task { [weak self] in
            guard let self else { return }
            signing = await model.state.worktree.signingFormat()
            template = await model.state.worktree.commitTemplate()
            applyTemplate()
            updateButton()
        }
    }

    func commands(_ state: CommandRules.State, showForm: @escaping (CommitUseCase.Operation) -> Void) -> [Command] {
        [
            Command(.commit, context: state.stagedCount > 0 ? String(localized: "command.commit.stagedCount", defaultValue: "\(state.stagedCount) staged", bundle: .module, comment: "Count of staged files after the Commit command.") : nil, blocker: CommitUseCase.Operation.commit.blocker(in: state), action: .run { showForm(.commit) }),
            Command(.commitAll, blocker: CommitUseCase.Operation.commitAll.blocker(in: state), action: .run { showForm(.commitAll) }),
            Command(.amend, blocker: CommitUseCase.Operation.amend.blocker(in: state), action: .run { showForm(.amend) }),
        ]
    }

    private var message: String {
        let subject = view.subjectText.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = view.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? subject : subject + "\n\n" + body
    }

    private func canSubmit(_ operation: CommitUseCase.Operation) -> Bool {
        guard !isCommitting, !view.subjectText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let state = model.state.commandState
        guard operation.blocker(in: state) == nil else { return false }
        return operation != .amend || state.stagedCount > 0 || message != amendedMessage || view.isSignOff
    }

    private func applyTemplate() {
        guard let template, !view.isAmend, view.subjectText.isEmpty, view.bodyText.isEmpty else { return }
        view.bodyText = template
    }

    private var buttonOperation: CommitUseCase.Operation {
        selectedOperation == .commit && view.isShiftHeld ? .commitAll : selectedOperation
    }

    func updateButton() {
        let operation = buttonOperation
        view.show(signing: signing, canCommit: canSubmit(operation), operation: operation)
    }

    func select(_ operation: CommitUseCase.Operation) {
        guard operation != selectedOperation else { return }
        let wasAmending = selectedOperation == .amend
        selectedOperation = operation
        view.isAmend = operation == .amend
        amendGeneration += 1
        let generation = amendGeneration
        amendedHead = nil
        guard operation == .amend else {
            if wasAmending {
                view.subjectText = draft?.subject ?? ""
                view.bodyText = draft?.body ?? ""
                draft = nil
            }
            updateButton()
            return
        }

        draft = (view.subjectText, view.bodyText)
        let worktree = model.state.worktree
        Task { [weak self] in
            let commit = await worktree.lastCommit()
            guard let self, generation == amendGeneration else { return }
            let last = commit?.message ?? ""
            amendedHead = commit?.id
            amendedMessage = last
            let parts = last.components(separatedBy: "\n")
            view.subjectText = parts.first ?? ""
            view.bodyText = parts.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            updateButton()
        }
    }

    private func submit(_ operation: CommitUseCase.Operation) {
        guard canSubmit(operation) else { return }
        let message = message
        let signOff = view.isSignOff
        // Without the box ticked no message was loaded: the amend replaces the HEAD the tab shows.
        let head = amendedHead ?? model.state.headSHA
        isCommitting = true
        updateButton()
        Task { [weak self, useCase] in
            await useCase.run(operation, message: message, signOff: signOff, amending: head)
            guard let self else { return }
            isCommitting = false
            updateButton()
        }
    }

    func clear() {
        amendGeneration += 1
        view.subjectText = ""
        view.bodyText = ""
        selectedOperation = .commit
        view.isAmend = false
        draft = nil
        amendedMessage = ""
        amendedHead = nil
        applyTemplate()
    }
}
