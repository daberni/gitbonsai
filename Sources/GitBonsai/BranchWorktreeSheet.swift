import GitBonsaiCore
import System
import AppKit
import GitEngine

/// Creates a branch or worktree and keeps the inputs available when git rejects the request.
@MainActor
final class BranchWorktreeSheet: NSViewController {
    private typealias N = Theme.NewBranch

    private let nameInput = TextInput(placeholder: "feature/…")
    private let picker: RefPicker
    private let worktreeBox = LabeledCheckbox(title: String(localized: "branch.new.inWorktree", defaultValue: "Check out in a new worktree", bundle: .module))
    private let checkoutBox = LabeledCheckbox(title: String(localized: "branch.new.checkout", defaultValue: "Check out", bundle: .module, comment: "Checkbox in the New Branch sheet: switch to the new branch."))
    private lazy var pathInput = TextInput(placeholder: String(localized: "common.folder", defaultValue: "Folder", bundle: .module), accessory: FieldIconButton(symbol: "folder", label: String(localized: "branch.new.chooseFolder", defaultValue: "Choose Folder…", bundle: .module), target: self, action: #selector(choosePath(_:))))
    private lazy var createButton = PrimaryButton(title: isWorktree ? String(localized: "worktree.new.create", defaultValue: "Create Worktree", bundle: .module) : String(localized: "branch.new.create", defaultValue: "Create Branch", bundle: .module))
    private let cancelButton = SecondaryButton(title: String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module))
    private let nameMessage = NSTextField(wrappingLabelWithString: "")
    private let pathMessage = NSTextField(wrappingLabelWithString: "")
    private let worktreeHint = NSTextField(wrappingLabelWithString: "")
    private var pathGroup: NSView!

    private let failureMessage = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private var feedback: NSStackView!
    private var failureDetails: FailureDetailsView?
    private var submit: Submit?
    private var submission: Task<Void, Never>?
    private var checkoutBlocker: CommandRules.Blocker?

    private let pasteboard: Pasteboard

    private let question: Question
    /// Once the folder was edited by hand it no longer follows the name.
    private var pathEdited = false
    /// Each edit of the name starts a new check; only the latest one may update the form.
    private var check = 0
    private var isNameValid = false

    init(question: Question, picker: RefPicker, pasteboard: Pasteboard) {
        self.question = question
        checkoutBlocker = question.checkoutBlocker
        self.picker = picker
        self.pasteboard = pasteboard
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Layout

    private var isWorktree: Bool { question.purpose == .worktree }

    private var sheetTitle: String {
        isWorktree ? String(localized: "worktree.new.title", defaultValue: "New Worktree", bundle: .module, comment: "Title of the sheet that creates a worktree.") : String(localized: "branch.new.title", defaultValue: "New Branch", bundle: .module, comment: "Title of the sheet that creates a branch.")
    }

    override func loadView() {
        let title = NSTextField(labelWithString: sheetTitle)
        title.font = Theme.title
        title.textColor = Theme.ink

        nameInput.field.setAccessibilityIdentifier("branchWorktree.name")
        pathInput.field.setAccessibilityIdentifier("branchWorktree.path")
        picker.button.setAccessibilityIdentifier("branchWorktree.start")
        checkoutBox.setAccessibilityIdentifier("branchWorktree.checkout")
        createButton.setAccessibilityIdentifier("branchWorktree.create")
        failureMessage.setAccessibilityIdentifier("branchWorktree.failure")
        nameInput.onChange = { [weak self] _ in self?.nameChanged() }
        nameInput.onCommand = { [weak self] command in self?.handle(command) ?? false }
        pathInput.font = Theme.mono
        // The end of a path names the new folder, so a long path gives up its beginning.
        pathInput.field.lineBreakMode = .byTruncatingHead
        pathInput.onChange = { [weak self] _ in
            self?.pathEdited = true
            self?.updateState()
        }
        pathInput.onCommand = { [weak self] command in self?.handle(command) ?? false }
        for message in [nameMessage, pathMessage, failureMessage] {
            message.font = Theme.caption
            message.textColor = Theme.persimmon
            message.isHidden = true
        }
        worktreeHint.font = Theme.caption
        worktreeHint.textColor = Theme.inkMuted
        worktreeBox.setAccessibilityIdentifier("branchWorktree.worktree")
        worktreeBox.target = self
        worktreeBox.action = #selector(worktreeToggled(_:))
        checkoutBox.isOn = checkoutBlocker == nil
        createButton.target = self
        createButton.action = #selector(create(_:))
        createButton.isEnabled = false
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed(_:))
        picker.onChange = { [weak self] _ in
            self?.followDefaultPath()
            self?.updateState()
        }

        let nameCaption = isWorktree ? String(localized: "worktree.new.newBranch", defaultValue: "New Branch", bundle: .module, comment: "Caption of the optional name of a branch the new worktree creates.") : String(localized: "common.name", defaultValue: "Name", bundle: .module)
        let startCaption = isWorktree ? String(localized: "worktree.new.branch", defaultValue: "Branch", bundle: .module, comment: "Caption of the branch, tag or commit the new worktree checks out.") : String(localized: "branch.new.startPoint", defaultValue: "Start point", bundle: .module, comment: "Where a new branch starts: a branch, tag or commit.")
        let name = field(caption: nameCaption, control: nameInput, message: nameMessage)
        let start = field(caption: startCaption, control: picker.button, message: nil)
        pathGroup = stack([pathInput, pathMessage, worktreeHint], spacing: Theme.TextField.captionGap)
        pathGroup.isHidden = true
        let follow = stack([worktreeBox, pathGroup, checkoutBox], spacing: Theme.Space.s)
        feedback = stack([failureMessage], spacing: Theme.Space.s)
        feedback.isHidden = true
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        let buttons = NSStackView(views: [cancelButton, createButton])
        buttons.spacing = N.buttonGap
        let footer = NSStackView(views: [progress, NSView(), buttons])
        footer.distribution = .fill

        if isWorktree {
            worktreeBox.isOn = true
            worktreeBox.isHidden = true
            checkoutBox.isHidden = true
            pathGroup.isHidden = false
        }
        // A worktree is chosen by its branch first; a new branch only when the picked one cannot be used.
        let fields = isWorktree ? [start, name] : [name, start]
        let form = stack([title] + fields + [follow, feedback, footer], spacing: N.groupSpacing)
        let root = NSView()
        form.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(form)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: N.width),
            form.topAnchor.constraint(equalTo: root.topAnchor, constant: N.padding),
            form.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: N.padding),
            form.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -N.padding),
            form.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -N.padding),
        ])
        view = root
        if let suggestedName = question.suggestedName {
            nameInput.stringValue = suggestedName
            isNameValid = true
        }
        followDefaultPath()
        updateState()
    }

    /// A caption above its control and, when given, the control's message below.
    private func field(caption: String, control: NSView, message: NSView?) -> NSView {
        let label = NSTextField(labelWithString: caption)
        label.font = Theme.caption
        label.textColor = Theme.inkMuted
        return stack([label, control] + [message].compactMap { $0 }, spacing: Theme.TextField.captionGap)
    }

    /// A vertical stack whose views take its full width, except checkboxes, which keep their box next to their title.
    private func stack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        for view in views where !(view is LabeledCheckbox) {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    // MARK: Validation

    private var name: String { nameInput.stringValue }

    /// The local branch a worktree checks out as it is: the picked one, when no worktree has it and no new name is given.
    private var reusedBranch: String? {
        question.reusedBranch(name: name, selection: picker.selection)
    }

    private func followDefaultPath() {
        guard !pathEdited else { return }
        let suffix = name.isEmpty ? reusedBranch ?? picker.selection?.commit.shortID ?? "" : name
        pathInput.stringValue = suffix.isEmpty ? "" : question.defaultPath(for: suffix).abbreviated
    }

    private func nameChanged() {
        followDefaultPath()
        check += 1
        let current = check
        let candidate = name
        isNameValid = false
        guard !candidate.isEmpty else {
            show(nil, in: nameMessage, input: nameInput)
            return
        }
        Task {
            let result = await question.checkName(candidate)
            guard current == check else { return }
            isNameValid = result == .valid
            let problem: RefString? = switch result {
            case .valid: nil
            case .exists: RefString(LocalizedStringResource("branch.new.exists", defaultValue: "A branch \(Ref.localBranch(candidate).pill) already exists.", bundle: .module))
            case .invalid: RefString(LocalizedStringResource("branch.new.invalidName", defaultValue: "Not a valid branch name. Spaces, ~ ^ : ? * [ \\ and “..” are not allowed.", bundle: .module))
            }
            show(problem, in: nameMessage, input: nameInput)
        }
        updateState()
    }

    /// Why the worktree folder cannot be used, or nil.
    private var pathProblem: String? {
        let path = FilePath(expandingTilde: pathInput.stringValue)
        guard !path.isEmpty else { return nil }
        switch FolderDestination.at(path) {
        case .missing, .emptyFolder: return nil
        case .file, .occupiedFolder, .unreadableFolder: return String(localized: "branch.new.folderNotEmpty", defaultValue: "Something is already there. git only creates a worktree in a new or empty folder.", bundle: .module)
        }
    }

    private func show(_ message: RefString?, in label: NSTextField, input: TextInput?) {
        if let message { label.setText(message) }
        let changed = label.isHidden != (message == nil)
        label.isHidden = message == nil
        input?.isInvalid = message != nil
        updateState()
        if changed { view.window?.fitSheetToContent() }
    }

    private func updateState() {
        let usesWorktree = worktreeBox.isOn
        let canEdit = submission == nil
        nameInput.field.isEnabled = canEdit
        pathInput.field.isEnabled = canEdit
        (pathInput.accessory as? NSControl)?.isEnabled = canEdit
        picker.button.isEnabled = canEdit
        worktreeBox.isEnabled = canEdit
        checkoutBox.isEnabled = canEdit && checkoutBlocker == nil
        checkoutBox.toolTip = checkoutBlocker?.reason.text
        cancelButton.isEnabled = submission == nil
        let problem = usesWorktree ? pathProblem : nil
        if usesWorktree {
            updateWorktreeHint()
            if pathMessage.stringValue != (problem ?? "") || pathMessage.isHidden != (problem == nil) {
                pathMessage.stringValue = problem ?? ""
                pathMessage.isHidden = problem == nil
                pathInput.isInvalid = problem != nil
                view.window?.fitSheetToContent()
            }
        }
        let pathReady = !usesWorktree || (!pathInput.stringValue.isEmpty && problem == nil)
        let canUseEmptyName = isWorktree && name.isEmpty
        createButton.isEnabled = canEdit && (isNameValid || canUseEmptyName) && pathReady && picker.selection != nil
    }

    private func updateWorktreeHint() {
        let message: String
        if !isWorktree || !name.isEmpty {
            message = String(localized: "branch.new.worktreeInfo", defaultValue: "The branch gets a folder of its own; this one stays as it is.", bundle: .module)
        } else if reusedBranch != nil {
            message = String(localized: "worktree.new.info", defaultValue: "Leave the new branch empty to check out the picked local branch itself. The current folder stays unchanged.", bundle: .module)
        } else {
            message = String(localized: "worktree.new.detachedInfo", defaultValue: "Without a branch name it stays detached.", bundle: .module)
        }
        guard worktreeHint.stringValue != message else { return }
        worktreeHint.stringValue = message
        view.window?.fitSheetToContent()
    }

    // MARK: Actions

    @objc private func worktreeToggled(_ sender: Any?) {
        pathGroup.isHidden = !worktreeBox.isOn
        checkoutBox.isHidden = worktreeBox.isOn
        updateState()
        view.window?.fitSheetToContent()
    }

    @objc private func choosePath(_ sender: Any?) {
        guard submission == nil, let window = view.window else { return }
        let title = String(localized: "branch.new.folderPanelTitle", defaultValue: "Worktree Folder", bundle: .module)
        let current = FilePath(expandingTilde: pathInput.stringValue)
        let directory = URL(fileURLWithPath: current.removingLastComponent().string)
        SheetSupport.chooseFolder(title: title, directory: directory, name: current.name, on: window) { [weak self] url in
            guard let self else { return }
            pathInput.stringValue = url.path
            pathEdited = true
            updateState()
        }
    }

    @objc private func create(_ sender: Any?) {
        confirm()
    }

    @objc private func cancelPressed(_ sender: Any?) {
        cancel()
    }

    /// ⏎ in a field confirms when the form is complete, Esc cancels.
    private func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            confirm()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancel()
            return true
        default:
            return false
        }
    }

    private func confirm() {
        guard createButton.isEnabled, submission == nil, let selection = picker.selection, let submit else { return }
        let path = worktreeBox.isOn ? FilePath(expandingTilde: pathInput.stringValue) : nil
        let request = question.request(name: name, selection: selection, checkout: checkoutBox.isOn, worktreePath: path)
        picker.close()
        showFailure(nil)
        progress.startAnimation(nil)
        submission = Task {
            let error: Error?
            do {
                try await submit(request)
                error = nil
            } catch let failure {
                error = failure
            }
            submission = nil
            progress.stopAnimation(nil)
            guard let error else {
                view.window?.endSheet(with: .OK)
                return
            }
            showFailure(error)
            updateState()
        }
        updateState()
    }

    private func showFailure(_ error: Error?) {
        if let failureDetails {
            feedback.removeArrangedSubview(failureDetails)
            failureDetails.removeFromSuperview()
        }
        failureDetails = nil
        feedback.isHidden = error == nil
        failureMessage.isHidden = error == nil
        if let error {
            let title = worktreeBox.isOn
                ? LocalizedStringResource("failure.worktree.notCreated", defaultValue: "Worktree not created", bundle: .module)
                : LocalizedStringResource("failure.branch.notCreated", defaultValue: "Branch not created", bundle: .module)
            let summary: RefString
            var details: String?
            if let blocker = error as? CommandRules.Blocker {
                checkoutBlocker = blocker
                checkoutBox.isOn = false
                summary = RefString(blocker.reason)
            } else if let gitError = error as? GitError {
                summary = gitError.summary
                details = gitError.details
            } else {
                summary = RefString(verbatim: error.localizedDescription)
            }
            if let details {
                let detailsView = FailureDetailsView(details: details, width: N.width - 2 * N.padding, pasteboard: pasteboard)
                detailsView.onToggle = { [weak self] in self?.view.window?.fitSheetToContent() }
                feedback.addArrangedSubview(detailsView)
                failureDetails = detailsView
            }
            failureMessage.setText(RefString(marked: "\(title.text)\n\(summary.marked)"))
        }
        view.window?.fitSheetToContent()
    }

    private func cancel() {
        guard submission == nil else { return }
        picker.close()
        view.window?.endSheet(with: .cancel)
    }

    override func cancelOperation(_ sender: Any?) {
        cancel()
    }

    private func makeSheetWindow() -> SheetWindow {
        let width = N.width
        let window = SheetWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: width, height: width)), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
        window.contentViewController = self
        window.title = sheetTitle
        window.onCancel = { [weak self] in self?.cancel() }
        window.onReturn = { [weak self] in self?.confirm() }
        window.fitSheetToContent()
        window.initialFirstResponder = nameInput.field
        return window
    }

    func run(on parent: NSWindow, submit: @escaping Submit) async {
        self.submit = submit
        let window = makeSheetWindow()
        _ = await window.runSheet(on: parent)
        await submission?.value
        self.submit = nil
    }
}
