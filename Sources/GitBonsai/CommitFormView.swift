import GitBonsaiCore
import AppKit

/// Subject, body, co-authors and sign-off, the signing note, amend and the commit button. The controller binds the form to repository state.
final class CommitFormView: NSView {
    private typealias M = Theme.CommitForm

    var onCommit: (() -> Void)?
    /// ⌥⌘⏎: commit as an amend of the last commit, with the message as typed.
    var onAmendCommit: (() -> Void)?
    /// ⇧⌘⏎ stages every change and commits.
    var onCommitAll: (() -> Void)?
    /// ⇧ was pressed or released while the window is active; the button shows "Commit All" while it is held.
    var onShiftChanged: (() -> Void)?
    private(set) var isShiftHeld = false
    private var flagsMonitor: Any?
    /// The Amend checkbox changed.
    var onAmendChanged: ((Bool) -> Void)?
    /// Typing changed subject or body.
    var onEdit: (() -> Void)?

    // The counter ends where the text of the body does.
    private let fields = CommitMessageFields(subjectFont: Theme.body, counterInset: Theme.TextField.inset.width)
    private let signing = NSTextField(labelWithString: "")
    private let amend = Checkbox(String(localized: "commit.form.amend", defaultValue: "Amend", bundle: .module, comment: "Checkbox: amend the last commit instead of making a new one."))
    private let signOff = Checkbox(String(localized: "commit.form.signOff", defaultValue: "Sign off", bundle: .module, comment: "Checkbox: add a Signed-off-by trailer with the committer's name."))
    private let commit = PushButton(String(localized: CommitFormView.title(of: .commit)), role: .primary)

    init() {
        super.init(frame: .zero)

        fields.onEdit = { [weak self] in self?.onEdit?() }

        signing.font = Theme.caption
        signing.textColor = Theme.inkMuted
        signing.lineBreakMode = .byTruncatingTail
        amend.target = self
        amend.action = #selector(amendChanged(_:))
        signOff.setAccessibilityIdentifier("commit.form.signOff")
        signOff.target = self
        signOff.action = #selector(signOffChanged(_:))

        commit.target = self
        commit.action = #selector(commitPressed(_:))
        commit.respondToCommandReturn()
        commit.toolTip = String(localized: "commit.form.commitToolTip", defaultValue: "Commit (⌘⏎), commit all changes (⇧⌘⏎), amend the last Commit with this message (⌥⌘⏎)", bundle: .module, comment: "Tooltip of the commit button with its shortcuts.")

        // The message, the sign-off row, then one row: the signing note on the left, amend and the button on the right.
        for view in [fields, signOff, signing, amend, commit] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        signing.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            fields.topAnchor.constraint(equalTo: topAnchor, constant: M.padding),
            fields.leadingAnchor.constraint(equalTo: leadingAnchor, constant: M.padding),
            fields.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -M.padding),
            signOff.topAnchor.constraint(equalTo: fields.bottomAnchor, constant: M.spacing),
            signOff.leadingAnchor.constraint(equalTo: fields.leadingAnchor),
            commit.topAnchor.constraint(equalTo: signOff.bottomAnchor, constant: M.spacing),
            commit.trailingAnchor.constraint(equalTo: fields.trailingAnchor),
            commit.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -M.padding),
            amend.trailingAnchor.constraint(equalTo: commit.leadingAnchor, constant: -Theme.Space.m),
            amend.centerYAnchor.constraint(equalTo: commit.centerYAnchor),
            signing.leadingAnchor.constraint(equalTo: fields.leadingAnchor),
            signing.centerYAnchor.constraint(equalTo: commit.centerYAnchor),
            signing.trailingAnchor.constraint(lessThanOrEqualTo: amend.leadingAnchor, constant: -Theme.Space.s),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    // Lies on the detail panel's glass without a ground of its own; only a hairline separates it from the details above.
    override func draw(_ dirtyRect: NSRect) {
        Theme.hairline.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: Theme.Stroke.hairline).fill()
    }

    // MARK: Content

    var subjectText: String {
        get { fields.subject }
        set { fields.subject = newValue }
    }

    var bodyText: String {
        get { fields.body }
        set { fields.body = newValue }
    }

    var message: String {
        get { fields.message }
        set { fields.message = newValue }
    }

    var hasSubject: Bool { fields.hasSubject }

    var isAmend: Bool {
        get { amend.isOn }
        set { amend.isOn = newValue }
    }

    var isSignOff: Bool {
        get { signOff.isOn }
        set { signOff.isOn = newValue }
    }

    private static func title(of operation: CommitUseCase.Operation) -> LocalizedStringResource {
        switch operation {
        case .commit: LocalizedStringResource("commit.form.commit", defaultValue: "Commit", bundle: .module, comment: "Button that commits.")
        case .commitAll: LocalizedStringResource("commit.form.commitAll", defaultValue: "Commit All", bundle: .module, comment: "The commit button while Shift is held: stages every change and commits.")
        case .amend: LocalizedStringResource("commit.form.amend", defaultValue: "Amend", bundle: .module, comment: "Button that amends the last commit.")
        }
    }

    func show(signing format: String?, canCommit: Bool, operation: CommitUseCase.Operation) {
        signing.stringValue = format.map { String(localized: "commit.form.signedWith", defaultValue: "Signed with \($0)", bundle: .module, comment: "The signing format, such as ssh or openpgp.") } ?? ""
        commit.isEnabled = canCommit
        commit.title = String(localized: Self.title(of: operation))
    }

    /// Puts the cursor into the subject, for the command bar's Commit and Amend.
    func focusSubject() {
        fields.focusSubject()
    }

    // MARK: Events

    @objc private func amendChanged(_ sender: Any?) {
        onAmendChanged?(isAmend)
    }

    @objc private func commitPressed(_ sender: Any?) {
        onCommit?()
    }

    /// Follows ⇧ through the app's events, wherever the focus is, so the button title changes while it is held.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        setShiftHeld(false)
        guard window != nil else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.setShiftHeld(event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .shift)
            return event
        }
    }

    private func setShiftHeld(_ held: Bool) {
        guard held != isShiftHeld else { return }
        isShiftHeld = held
        onShiftChanged?()
    }

    @objc private func signOffChanged(_ sender: Any?) {
        onEdit?()
    }

    /// ⇧⌘⏎ and ⌥⌘⏎ anywhere in the window while the form shows; ⌘⏎ belongs to the commit button.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.keyCode == KeyCode.return, !isHiddenOrHasHiddenAncestor else { return super.performKeyEquivalent(with: event) }
        switch event.modifierFlags.intersection(.deviceIndependentFlagsMask) {
        case [.command, .shift] where onCommitAll != nil: onCommitAll?()
        case [.command, .option] where onAmendCommit != nil: onAmendCommit?()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
