import GitBonsaiCore
import GitEngine
import AppKit

/// The commit header of the detail panel while its message is edited in place: subject and body in the commit form's style, then one row with a quiet line on what saving rewrites beside Cancel and Save.
/// Given the height of the message it replaces, it takes exactly that height (or its minimum), so nothing below moves when editing starts or ends.
/// It only shows and collects; `RewordUseCase` decides what happens.
final class CommitMessageEditor: NSView, NSTextViewDelegate, MessageEditor {
    private typealias M = Theme.MessageEditor

    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?

    private let counter = NSTextField(labelWithString: "")
    let subject: TextInput
    private let bodyBox = FieldBox()
    let body = PlainTextView()
    /// Past the maximum height the body scrolls inside its box.
    private let bodyScroll = NSScrollView()
    private var bodyHeight: NSLayoutConstraint!
    let saveButton = PrimaryButton(title: String(localized: "commit.editor.save", defaultValue: "Save", bundle: .module, comment: "Saves an edited commit message"))
    let cancelButton = SecondaryButton(title: String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module))
    private let note = NSTextField(labelWithString: "")
    private let original: String
    /// The height of the shown message the editor stands in for; nil lets the body grow with its text.
    private let matchedHeight: CGFloat?
    /// Saving waits for a plan; without one, or while git runs, the button stays off.
    var canSave = false { didSet { updateSaveButton() } }
    var isSaving = false {
        didSet {
            subject.field.isEditable = !isSaving
            body.isEditable = !isSaving
            cancelButton.isEnabled = !isSaving
            updateSaveButton()
        }
    }

    init(message: String, height: CGFloat? = nil) {
        original = message
        matchedHeight = height
        subject = TextInput(accessory: counter, accessoryWidth: M.counterWidth)
        super.init(frame: .zero)
        let (subjectText, bodyText) = Self.split(message)
        subject.stringValue = subjectText
        subject.font = Theme.title
        subject.placeholder = String(localized: "commit.message.subject", defaultValue: "Subject", bundle: .module, comment: "Placeholder: first line of a commit message")
        counter.font = Theme.captionDigits
        counter.alignment = .right
        subject.onChange = { [weak self] _ in self?.edited() }
        subject.onCommand = { [weak self] selector in self?.handle(selector) ?? false }
        buildBody(bodyText)
        note.font = Theme.caption
        note.textColor = Theme.inkMuted
        note.isSelectable = false
        note.lineBreakMode = .byTruncatingTail
        note.cell?.truncatesLastVisibleLine = true
        note.maximumNumberOfLines = 1
        note.stringValue = " "
        saveButton.respondsToCommandReturn = true
        saveButton.toolTip = String(localized: "commit.editor.saveToolTip", defaultValue: "Save (⌘⏎)", bundle: .module)
        saveButton.target = self
        saveButton.action = #selector(savePressed(_:))
        cancelButton.toolTip = String(localized: "commit.editor.cancelToolTip", defaultValue: "Cancel (Esc)", bundle: .module)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed(_:))
        layout(views: [subject, bodyBox, saveButton, cancelButton, note])
        updateCounter()
        updateSaveButton()
    }

    required init?(coder: NSCoder) { nil }

    /// The edited message: the subject, and the body after a blank line when there is one.
    var message: String {
        let subjectText = subject.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let bodyText = body.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return bodyText.isEmpty ? subjectText : "\(subjectText)\n\n\(bodyText)"
    }

    var isSaveEnabled: Bool { saveButton.isEnabled }
    var isShown: Bool { window != nil }

    var isChanged: Bool { message != original.trimmingCharacters(in: .whitespacesAndNewlines) }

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
        window?.makeFirstResponder(subject.field)
        guard let editor = subject.field.currentEditor() else { return }
        let end = NSRange(location: (subject.stringValue as NSString).length, length: 0)
        editor.selectedRange = end
        editor.scrollRangeToVisible(end)
    }

    private static func split(_ message: String) -> (String, String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let newline = trimmed.firstIndex(of: "\n") else { return (trimmed, "") }
        return (String(trimmed[..<newline]), trimmed[newline...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Layout

    private func buildBody(_ text: String) {
        body.string = text
        body.placeholder = String(localized: "commit.message.body", defaultValue: "Body (optional)", bundle: .module, comment: "Placeholder: the commit message after the subject")
        body.font = Theme.body
        body.textColor = Theme.ink
        body.insertionPointColor = Theme.ink
        body.drawsBackground = false
        body.isRichText = false
        body.allowsUndo = true
        // Text starts where the subject's does, as in the commit form.
        body.textContainer?.lineFragmentPadding = 0
        body.textContainerInset = NSSize(width: Theme.TextField.inset.width - Theme.Control.focusWidth, height: Theme.TextField.inset.height)
        body.textContainer?.widthTracksTextView = true
        body.isVerticallyResizable = true
        body.isHorizontallyResizable = false
        body.autoresizingMask = [.width]
        body.focusRingType = .none
        body.delegate = self
        body.onFocusChange = { [weak self] focused in self?.bodyBox.isFocused = focused }
        bodyScroll.documentView = body
        bodyScroll.drawsBackground = false
        bodyScroll.hasVerticalScroller = true
        bodyScroll.autohidesScrollers = true
        bodyScroll.translatesAutoresizingMaskIntoConstraints = false
        bodyBox.addSubview(bodyScroll)
        let inset = Theme.Control.focusWidth
        bodyHeight = bodyBox.heightAnchor.constraint(equalToConstant: M.bodyMinimumHeight)
        NSLayoutConstraint.activate([
            bodyScroll.topAnchor.constraint(equalTo: bodyBox.topAnchor, constant: inset),
            bodyScroll.leadingAnchor.constraint(equalTo: bodyBox.leadingAnchor, constant: inset),
            bodyScroll.trailingAnchor.constraint(equalTo: bodyBox.trailingAnchor, constant: -inset),
            bodyScroll.bottomAnchor.constraint(equalTo: bodyBox.bottomAnchor, constant: -inset),
            bodyHeight,
        ])
    }

    /// Subject, body, and under them the note with the buttons at its right.
    private func layout(views: [NSView]) {
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            subject.topAnchor.constraint(equalTo: topAnchor),
            subject.leadingAnchor.constraint(equalTo: leadingAnchor),
            subject.trailingAnchor.constraint(equalTo: trailingAnchor),
            bodyBox.topAnchor.constraint(equalTo: subject.bottomAnchor, constant: M.spacing),
            bodyBox.leadingAnchor.constraint(equalTo: leadingAnchor),
            bodyBox.trailingAnchor.constraint(equalTo: trailingAnchor),
            saveButton.topAnchor.constraint(equalTo: bodyBox.bottomAnchor, constant: M.spacing),
            saveButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            cancelButton.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -M.spacing),
            saveButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            note.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
            note.leadingAnchor.constraint(equalTo: leadingAnchor),
            note.trailingAnchor.constraint(lessThanOrEqualTo: cancelButton.leadingAnchor, constant: -M.spacing),
        ])
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    /// The body grows with its text up to its maximum; the width it wraps at follows the panel.
    override func layout() {
        super.layout()
        fitBody()
    }

    /// Measured at the width without a scroller, like `CommitMessageView`, so an autohiding legacy scroller cannot flip the wrap and the height back and forth.
    private func fitBody() {
        let fullWidth = NSScrollView.contentSize(forFrameSize: bodyScroll.frame.size, horizontalScrollerClass: nil, verticalScrollerClass: nil, borderType: bodyScroll.borderType, controlSize: .regular, scrollerStyle: bodyScroll.scrollerStyle).width
        let fullText = measuredBodyHeight(width: fullWidth)
        let height: CGFloat
        if let matchedHeight {
            // The subject, the button row and the gaps are fixed; the body takes the rest of the message's height and scrolls beyond it.
            let fixed = subject.fittingSize.height + saveButton.fittingSize.height + 2 * M.spacing
            height = max(M.bodyMinimumHeight, matchedHeight - fixed)
        } else {
            height = min(max(M.bodyMinimumHeight, fullText), M.bodyMaximumHeight)
        }
        if fullText > height, bodyScroll.scrollerStyle == .legacy {
            body.frame.size.width = fullWidth - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        }
        if bodyHeight.constant != height { bodyHeight.constant = height }
    }

    private func measuredBodyHeight(width: CGFloat) -> CGFloat {
        body.frame.size.width = width
        guard let manager = body.layoutManager, let container = body.textContainer else { return 0 }
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height + 2 * body.textContainerInset.height + 2 * Theme.Control.focusWidth)
    }

    // MARK: Events

    private func edited() {
        updateCounter()
        updateSaveButton()
    }

    func textDidChange(_ notification: Notification) {
        body.needsDisplay = true
        fitBody()
        updateSaveButton()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        commandSelector == #selector(cancelOperation(_:)) || commandSelector == #selector(NSTextView.complete(_:)) ? handle(commandSelector) : false
    }

    /// Escape cancels from either field; Return in the subject saves.
    private func handle(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(cancelOperation(_:)), #selector(NSTextView.complete(_:)):
            guard !isSaving else { return true }
            onCancel?()
            return true
        case #selector(insertNewline(_:)):
            if saveButton.isEnabled { onSave?() }
            return true
        default:
            return false
        }
    }

    private func updateCounter() {
        typealias F = Theme.CommitForm
        let count = subject.stringValue.count
        counter.stringValue = count > 0 ? "\(count)" : ""
        counter.textColor = count > F.subjectLimit ? Theme.persimmon : count > F.subjectWarning ? Theme.ochre : Theme.inkFaint
    }

    private func updateSaveButton() {
        let hasSubject = !subject.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        saveButton.isEnabled = canSave && !isSaving && hasSubject && isChanged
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
