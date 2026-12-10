import GitBonsaiCore
import AppKit
import GitEngine

/// "from <old base> to <target>" at the top of the interactive rebase sheet. The old base is a `RefPicker`: the detected candidates under "Suggestions", then branches, remote branches and tags, or any commit typed.
/// Each choice loads a new range and cancels any earlier selection still loading.
@MainActor
final class RebaseBasePicker: NSStackView {
    private typealias M = Theme.InteractiveRebase

    private let picker: RefPicker
    private let status = NSTextField(labelWithString: "")
    private var current: Revision
    private var currentNote: InteractiveRebaseUseCase.BaseNote?
    private var loadTask: Task<Void, Never>?
    var onSelectionChange: (() -> Void)?

    var hasAppliedSelection: Bool { picker.selection?.revision == current }
    private let model: InteractiveRebaseUseCase.Model
    private let worktree: Worktree

    /// `base` is chosen first; `catalog` lists it with the other candidates under its current section.
    init(base: RefCatalog.Item, catalog: RefCatalog, worktree: Worktree, initialNote: InteractiveRebaseUseCase.BaseNote, model: InteractiveRebaseUseCase.Model) {
        self.model = model
        self.worktree = worktree
        current = base.revision
        currentNote = initialNote
        picker = RefPicker(worktree: worktree)
        super.init(frame: .zero)
        picker.sectionTitles[.current] = String(localized: "rebase.basePicker.suggestions", defaultValue: "Suggestions", bundle: .module, comment: "Section of the base picker with the detected old bases.")
        picker.setCatalog(catalog, selection: base)
        picker.button.toolTip = String(localized: "rebase.basePicker.toolTip", defaultValue: "The old base: its commits and everything before them stay behind", bundle: .module)
        picker.button.setAccessibilityIdentifier("rebase.base")
        status.setAccessibilityIdentifier("rebase.baseStatus")
        picker.button.setAccessibilityLabel(String(localized: "rebase.basePicker.accessibility", defaultValue: "Old base", bundle: .module))
        // Captions between the controls of one line, "from <old base> to <target>"; the controls cannot sit inside one sentence.
        let from = Self.caption(String(localized: "rebase.basePicker.from", defaultValue: "from", bundle: .module, comment: "Rebase sheet, before the old base picker: from <old base> to <target>."))
        let to = Self.caption(String(localized: "rebase.basePicker.to", defaultValue: "to", bundle: .module, comment: "Rebase sheet, before the target: from <old base> to <target>."))
        let target = RefString(LocalizedStringResource("rebase.sheet.target", defaultValue: "\(InteractiveRebaseUseCase.Model.targetName(model.namedRef).marked) · \(model.targetCommit.id.pill) “\(model.targetCommit.subject)”", bundle: .module))
        let targetLabel = NSTextField(labelWithString: "")
        targetLabel.font = Theme.bodyMedium
        targetLabel.textColor = Theme.ink
        targetLabel.lineBreakMode = .byTruncatingTail
        targetLabel.setText(target)
        targetLabel.toolTip = target.plain
        targetLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        orientation = .horizontal
        alignment = .centerY
        spacing = Theme.Space.s
        for control in [from, picker.button, to, targetLabel, status] { addArrangedSubview(control) }
        setCustomSpacing(Theme.Space.l, after: targetLabel)
        picker.button.widthAnchor.constraint(equalToConstant: M.baseFieldWidth).isActive = true
        picker.onChange = { [weak self] item in self?.selectBase(item.revision) }
        show(Self.noteText(initialNote))
    }

    required init?(coder: NSCoder) { nil }

    private static func noteText(_ note: InteractiveRebaseUseCase.BaseNote) -> String {
        switch note {
        case .inPlace: String(localized: "rebase.base.inPlace", defaultValue: "in place", bundle: .module, comment: "Next to the old base of an interactive rebase: the commits stay on their base and only the list is edited.")
        case .detected: String(localized: "rebase.base.detected", defaultValue: "detected", bundle: .module, comment: "Next to the old base of an interactive rebase: the app found it.")
        case .ambiguous: String(localized: "rebase.base.ambiguous", defaultValue: "ambiguous: please check the base", bundle: .module)
        case .plain: String(localized: "rebase.base.plain", defaultValue: "merge base, nothing better detected", bundle: .module)
        }
    }

    private static func caption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Theme.caption
        label.textColor = Theme.inkMuted
        return label
    }

    private enum StatusStyle { case note, problem, rawOutput }

    private func show(_ text: String?, style: StatusStyle = .note) {
        status.font = style == .rawOutput ? Theme.monoSmall : Theme.caption
        status.stringValue = text ?? ""
        status.toolTip = text
        status.textColor = style == .note ? Theme.inkMuted : Theme.persimmon
    }

    func cancelPendingLoad() {
        loadTask?.cancel()
        loadTask = nil
    }

    private func selectBase(_ revision: Revision) {
        cancelPendingLoad()
        onSelectionChange?()
        guard revision != current else {
            show(currentNote.map(Self.noteText))
            return
        }
        show(nil)
        loadTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let change = await model.changeBase(to: revision, in: worktree)
            guard !Task.isCancelled else { return }
            loadTask = nil
            switch change {
            case .applied(let inPlace):
                current = revision
                currentNote = inPlace ? .inPlace : nil
                show(currentNote.map(Self.noteText))
                onSelectionChange?()
            case .notACommit(let revision):
                let name = revision.rawValue
                show(String(localized: "rebase.base.notACommit", defaultValue: "“\(name)” is not a commit", bundle: .module), style: .problem)
            case .failed(let gitError as GitError):
                if let output = gitError.details {
                    show(output, style: .rawOutput)
                } else {
                    show(gitError.summary.plain, style: .problem)
                }
            case .failed(let error):
                show(error.localizedDescription, style: .problem)
            case .cancelled:
                return
            }
        }
    }
}
