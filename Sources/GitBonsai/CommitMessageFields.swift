import AppKit

/// The fields of a commit message, for the commit form and the message edited in place: the subject with its length, and the body below it.
final class CommitMessageFields: NSView, NSTextViewDelegate {
    private typealias M = Theme.CommitForm

    /// Typing changed the subject or the body.
    var onEdit: (() -> Void)?
    /// Return in the subject; unset, the field keeps its own behaviour.
    var onSubmit: (() -> Void)?
    /// Escape in either field; unset, the fields keep their own behaviour.
    var onCancel: (() -> Void)?

    private let subjectInput: TextInput
    private let counter = NSTextField(labelWithString: "")
    private let bodyArea = TextArea()
    private lazy var bodyHeightConstraint = bodyArea.heightAnchor.constraint(equalToConstant: M.bodyHeight)

    /// `counterInset` is the distance of the subject's length from the edge of its box.
    init(subjectFont: NSFont, counterInset: CGFloat) {
        subjectInput = TextInput(accessory: counter, accessoryWidth: M.counterWidth, accessoryInset: counterInset)
        super.init(frame: .zero)

        subjectInput.font = subjectFont
        subjectInput.placeholder = String(localized: "commit.message.subject", defaultValue: "Subject", bundle: .module, comment: "Placeholder of the commit message subject.")
        subjectInput.onChange = { [weak self] _ in
            self?.updateCounter()
            self?.onEdit?()
        }
        subjectInput.onCommand = { [weak self] selector in self?.handle(selector, inSubject: true) ?? false }
        counter.font = Theme.captionDigits
        counter.alignment = .right

        bodyArea.textView.placeholder = String(localized: "commit.message.body", defaultValue: "Body (optional)", bundle: .module, comment: "Placeholder of the commit message body.")
        bodyArea.textView.delegate = self

        for view in [subjectInput, bodyArea] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            subjectInput.topAnchor.constraint(equalTo: topAnchor),
            subjectInput.leadingAnchor.constraint(equalTo: leadingAnchor),
            subjectInput.trailingAnchor.constraint(equalTo: trailingAnchor),
            bodyArea.topAnchor.constraint(equalTo: subjectInput.bottomAnchor, constant: M.spacing),
            bodyArea.leadingAnchor.constraint(equalTo: leadingAnchor),
            bodyArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            bodyArea.bottomAnchor.constraint(equalTo: bottomAnchor),
            bodyHeightConstraint,
        ])
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Content

    var subject: String {
        get { subjectInput.stringValue }
        set { subjectInput.stringValue = newValue; updateCounter() }
    }

    var body: String {
        get { bodyArea.textView.string }
        set { bodyArea.textView.string = newValue; bodyArea.textView.needsDisplay = true }
    }

    /// The subject, and the body after a blank line when there is one. Setting it takes the first line as the subject, unlike `Commit.subject`, which joins the lines of the first paragraph as git's `%s` does.
    var message: String {
        get {
            let subject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return body.isEmpty ? subject : "\(subject)\n\n\(body)"
        }
        set {
            let lines = newValue.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
            subject = lines[0]
            body = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    var hasSubject: Bool { !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var isEditable = true {
        didSet {
            subjectInput.field.isEditable = isEditable
            bodyArea.textView.isEditable = isEditable
        }
    }

    /// The height of the body's box; a longer text scrolls inside it.
    var bodyHeight: CGFloat {
        get { bodyHeightConstraint.constant }
        set { if newValue != bodyHeight { bodyHeightConstraint.constant = newValue } }
    }

    /// The height at which the box shows all of the body at the current width.
    var bodyContentHeight: CGFloat { bodyArea.contentHeight(width: bounds.width) }

    /// Puts the cursor into the subject with its text selected, or at its end.
    func focusSubject(atEnd: Bool = false) {
        window?.makeFirstResponder(subjectInput.field)
        guard atEnd, let editor = subjectInput.field.currentEditor() else { return }
        let end = NSRange(location: (subject as NSString).length, length: 0)
        editor.selectedRange = end
        editor.scrollRangeToVisible(end)
    }

    /// Ochre and then persimmon once the subject gets long, empty without one.
    private func updateCounter() {
        let count = subject.count
        counter.stringValue = count > 0 ? "\(count)" : ""
        counter.textColor = count > M.subjectLimit ? Theme.persimmon : count > M.subjectWarning ? Theme.ochre : Theme.inkFaint
    }

    // MARK: Events

    func textDidChange(_ notification: Notification) {
        bodyArea.textView.needsDisplay = true
        onEdit?()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        handle(commandSelector, inSubject: false)
    }

    private func handle(_ selector: Selector, inSubject: Bool) -> Bool {
        let action: (() -> Void)? = switch selector {
        case #selector(cancelOperation(_:)), #selector(NSTextView.complete(_:)): onCancel
        case #selector(insertNewline(_:)) where inSubject: onSubmit
        default: nil
        }
        action?()
        return action != nil
    }
}
