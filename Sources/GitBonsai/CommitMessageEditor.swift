import GitBonsaiCore
import GitEngine
import AppKit

/// The commit header of the detail panel while its message is edited in place: subject and body in the commit form's style, then one row with a quiet line on what saving rewrites beside Cancel and Save.
/// Given the height of the message it replaces, it takes exactly that height (or its minimum), so nothing below moves when editing starts or ends.
/// It only shows and collects; `RewordUseCase` decides what happens.
final class CommitMessageEditor: NSView, MessageEditor {
    private typealias M = Theme.MessageEditor

    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?

    private let fields = CommitMessageFields(subjectFont: Theme.title, counterInset: Theme.TextField.inset.width - Theme.TextField.accessoryGap)
    private let saveButton = PushButton(String(localized: "commit.editor.save", defaultValue: "Save", bundle: .module, comment: "Saves an edited commit message"), role: .primary)
    private let cancelButton = PushButton(String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module))
    private let note = NSTextField(labelWithString: "")
    private let original: String
    /// The height of the shown message the editor stands in for; nil lets the body grow with its text.
    private let matchedHeight: CGFloat?
    /// Saving waits for a plan; without one, or while git runs, the button stays off.
    var canSave = false { didSet { updateSaveButton() } }
    var isSaving = false {
        didSet {
            fields.isEditable = !isSaving
            cancelButton.isEnabled = !isSaving
            updateSaveButton()
        }
    }

    init(message: String, height: CGFloat? = nil) {
        original = message
        matchedHeight = height
        super.init(frame: .zero)

        // Escape cancels from either field; Return in the subject saves.
        fields.onEdit = { [weak self] in
            self?.fitBody()
            self?.updateSaveButton()
        }
        fields.onSubmit = { [weak self] in
            guard let self, isSaveEnabled else { return }
            onSave?()
        }
        fields.onCancel = { [weak self] in
            guard let self, !isSaving else { return }
            onCancel?()
        }

        note.font = Theme.caption
        note.textColor = Theme.inkMuted
        note.isSelectable = false
        note.lineBreakMode = .byTruncatingTail
        note.cell?.truncatesLastVisibleLine = true
        note.maximumNumberOfLines = 1
        note.stringValue = " "

        saveButton.respondToCommandReturn()
        saveButton.toolTip = String(localized: "commit.editor.saveToolTip", defaultValue: "Save (⌘⏎)", bundle: .module)
        saveButton.target = self
        saveButton.action = #selector(savePressed(_:))
        cancelButton.toolTip = String(localized: "commit.editor.cancelToolTip", defaultValue: "Cancel (Esc)", bundle: .module)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed(_:))

        // The message, and under it the note with the buttons at its right.
        for view in [fields, saveButton, cancelButton, note] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            fields.topAnchor.constraint(equalTo: topAnchor),
            fields.leadingAnchor.constraint(equalTo: leadingAnchor),
            fields.trailingAnchor.constraint(equalTo: trailingAnchor),
            saveButton.topAnchor.constraint(equalTo: fields.bottomAnchor, constant: M.spacing),
            saveButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            saveButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            cancelButton.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -M.spacing),
            note.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
            note.leadingAnchor.constraint(equalTo: leadingAnchor),
            note.trailingAnchor.constraint(lessThanOrEqualTo: cancelButton.leadingAnchor, constant: -M.spacing),
        ])

        fields.message = message
        updateSaveButton()
    }

    required init?(coder: NSCoder) { nil }

    var message: String { fields.message }

    var isSaveEnabled: Bool { saveButton.isEnabled }
    var isShown: Bool { window != nil }

    private var isChanged: Bool { message != original.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// What saving rewrites, in one line.
    func showNote(_ note: RewordUseCase.Note) {
        self.note.font = Theme.caption
        self.note.isSelectable = false
        self.note.setText(note.text)
        self.note.toolTip = self.note.stringValue
    }

    func showProblem(_ error: Error) {
        note.font = Theme.caption
        note.isSelectable = false
        if let gitError = error as? GitError {
            if let output = gitError.details {
                note.font = Theme.monoSmall
                note.isSelectable = true
                note.stringValue = output
            } else {
                note.setText(gitError.summary)
            }
        } else {
            note.setText(RefString(verbatim: error.localizedDescription))
        }
        // One line beside the buttons; the tooltip has all of it.
        note.toolTip = note.stringValue
    }

    /// The subject takes the focus with the cursor at its end.
    /// The window built its key view loop before the editor existed, so Tab reaches the editor's fields and buttons only once the loop is rebuilt.
    func focus() {
        window?.contentView?.layoutSubtreeIfNeeded()
        window?.recalculateKeyViewLoop()
        fields.focusSubject(atEnd: true)
    }

    // MARK: Layout

    /// The width the body wraps at follows the panel.
    override func layout() {
        super.layout()
        fitBody()
    }

    /// The body takes what the subject, the button row and the gaps leave of the message's height; without one it grows with its text up to its maximum. Beyond that it scrolls.
    private func fitBody() {
        let height = if let matchedHeight {
            matchedHeight - Theme.TextField.height - saveButton.fittingSize.height - 2 * M.spacing
        } else {
            min(fields.bodyContentHeight, M.bodyMaximumHeight)
        }
        fields.bodyHeight = max(M.bodyMinimumHeight, height)
    }

    // MARK: Events

    private func updateSaveButton() {
        saveButton.isEnabled = canSave && !isSaving && fields.hasSubject && isChanged
    }

    @objc private func savePressed(_ sender: Any?) {
        onSave?()
    }

    @objc private func cancelPressed(_ sender: Any?) {
        onCancel?()
    }
}

private extension RewordUseCase.Note {
    /// "Rewrites 3 commits · 3 already on origin/develop", with what happens to uncommitted changes and branches that move along.
    var text: RefString {
        var parts: [LocalizedStringResource] = [LocalizedStringResource("commit.reword.rewrites", defaultValue: "Rewrites \(commits) commits", bundle: .module)]
        if published > 0 {
            parts.append(upstream.map { LocalizedStringResource("commit.reword.alreadyOnRemote", defaultValue: "\(published) already on \(Pill(text: $0, kind: .remoteBranch))", bundle: .module) } ?? LocalizedStringResource("commit.reword.alreadyOnUpstream", defaultValue: "\(published) already on the upstream", bundle: .module))
        }
        if !moving.isEmpty { parts.append(LocalizedStringResource("commit.reword.alsoMoves", defaultValue: "also moves \(moving.map(\.pill.marked).joined(separator: ", "))", bundle: .module)) }
        if stagedStayOut { parts.append(LocalizedStringResource("commit.reword.stagedStayOut", defaultValue: "staged changes stay out (--only)", bundle: .module)) }
        if autostash { parts.append(LocalizedStringResource("commit.reword.autostash", defaultValue: "local changes are set aside (--autostash)", bundle: .module)) }
        return RefString(marked: parts.map { String(localized: $0) }.joined(separator: " · "))
    }
}
