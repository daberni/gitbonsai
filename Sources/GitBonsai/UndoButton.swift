import AppKit
import GitBonsaiCore

/// "Undo" in the status bar, shown while `UndoHistory` offers an operation.
@MainActor
final class UndoButton {
    let button = NSButton(title: String(localized: "history.undo.button", defaultValue: "Undo", bundle: .module, comment: "Status line button that undoes the last local operation."), target: nil, action: nil)
    let history: UndoHistory

    init(context: TabContext) {
        history = UndoHistory(context: context.repositoryContext)
        button.bezelStyle = .accessoryBarAction
        button.controlSize = .small
        button.font = Theme.caption
        button.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(pressed)
        button.isHidden = true
        history.onChange = { [weak self] in self?.show() }
    }

    func update() { history.update() }

    private func show() {
        button.isHidden = history.pending == nil
        button.toolTip = history.toolTip
        button.superview?.needsLayout = true
    }

    @objc private func pressed() { history.undo() }
}

private extension UndoHistory {
    /// What the offer undoes, for the button's tooltip.
    var toolTip: String? {
        guard let pending else { return nil }
        if case .rebase(let undo) = pending.step {
            let sha = undo.before.short
            return String(localized: "rebase.undo.toolTip", defaultValue: "Resets \(undo.shortBranch ?? "HEAD") to where it was before the rebase (ORIG_HEAD \(sha))", bundle: .module)
        }
        return String(localized: "history.undo.toolTip", defaultValue: "Undoes \(pending.operation) (\(pending.step.commandLine))", bundle: .module, comment: "Tooltip of the status line's Undo; the arguments are git commands.")
    }
}
