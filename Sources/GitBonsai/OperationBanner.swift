import GitBonsaiCore
import AppKit
import GitEngine

@MainActor
protocol OperationBannerDelegate: AnyObject {
    /// Conflicts are open: the first conflicted file opens in the conflict view.
    func operationBannerDidRequestResolve()
    /// Every unmerged file is staged as it is on disk, conflict markers included.
    func operationBannerDidRequestMarkAllResolved()
    /// The rebase waits for its plan; the sheet opens again.
    func operationBannerDidRequestPlan()
    func operationBannerDidStopOnConflicts(_ kind: OperationProgress.Kind, count: Int)
}

/// The banner above the history while git is in the middle of a rebase, cherry-pick, revert or merge, and its actions.
/// It follows the repository: it appears on every refresh that finds the operation, also right after the app opens, and goes away once git has finished.
@MainActor
final class OperationBannerController: CommandProvider {
    let view = OperationBannerView()
    private let viewModel: RepositoryViewModel
    private let prompter: any Prompting
    private var isRunning = false
    weak var delegate: (any OperationBannerDelegate)?
    /// The layout hides the banner's slot with it, so a hidden banner takes no room in the column.
    var onVisibilityChange: ((Bool) -> Void)?

    init(context: TabContext) {
        viewModel = context.model
        prompter = context.prompter
        view.isHidden = true
        view.onPrimary = { [weak self] in self?.performPrimary() }
        view.onSkip = { [weak self] in self?.perform(.skip) }
        view.onMarkAllResolved = { [weak self] in self?.delegate?.operationBannerDidRequestMarkAllResolved() }
        view.onAbort = { [weak self] in self?.perform(.abort) }
    }

    func update() {
        guard let progress = viewModel.state.operationProgress else {
            setHidden(true)
            return
        }
        let conflicts = viewModel.state.status?.openConflicts.count ?? 0
        // A merge names what it brings in, a rebase where it replays onto.
        let target = progress.kind == .merge ? progress.commit : progress.onto
        let state = viewModel.state.commandState
        let step = CommandRules.operationStep(state, stop: progress.stop)
        let isEnabled = blocker(for: .abort, in: state) == nil
        view.show(text: { [weak self] fit in Self.describe(progress, conflicts: conflicts, ontoName: target.map { self?.name(of: $0, limit: fit.nameLimit) ?? RefString(marked: $0.pill.marked) }, fit: fit) }, step: step, canSkip: progress.kind.canSkip && progress.stop != .planning, isEnabled: isEnabled)
        setHidden(false)
    }

    private func setHidden(_ hidden: Bool) {
        view.isHidden = hidden
        onVisibilityChange?(hidden)
    }

    /// What the banner says: the operation, which may shorten, and its state, which always shows whole.
    fileprivate struct Description {
        /// "Rebase of feature onto main"
        let head: RefString
        /// "Step 3 of 7, 2 conflicts", or at an edit stop "Stopped to edit 1a2b3c4 “Subject” · Step 3 of 7"
        let state: RefString
    }

    /// How far the banner's text gives way to a narrow window.
    fileprivate struct Fit: Equatable {
        /// Shortens branch names and the subject in their middle; 0 leaves only the operation's name, nil the full names.
        var nameLimit: Int?
        /// Leaves out "no open conflicts", which the primary button already says.
        var dropsResolved = false
        /// "3/7" instead of "Step 3 of 7".
        var compactStep = false

        /// Names give way first, then the state's wording, then the rest of the names.
        static let steps: [Fit] = [Fit(), Fit(nameLimit: 32), Fit(nameLimit: 24), Fit(nameLimit: 16, dropsResolved: true), Fit(nameLimit: 16, dropsResolved: true, compactStep: true), Fit(nameLimit: 10, dropsResolved: true, compactStep: true), Fit(nameLimit: 6, dropsResolved: true, compactStep: true), Fit(nameLimit: 0, dropsResolved: true, compactStep: true)]
    }

    /// The operation's name is git's own word and stays the same in every language.
    private static func describe(_ progress: OperationProgress, conflicts: Int, ontoName: RefString?, fit: Fit = Fit()) -> Description {
        let nameLimit = fit.nameLimit
        let label = progress.kind.label
        let from = progress.branch.map { Pill(text: shortened($0.shortName, to: nameLimit), kind: .branch).marked }
        let onto = ontoName?.marked
        let commit = progress.commit.map(\.pill.marked)
        let full: RefString = switch progress.kind {
        case .rebase:
            if let from, let onto { RefString(LocalizedStringResource("operation.banner.fromOnto", defaultValue: "\(label) of \(from) onto \(onto)", bundle: .module)) }
            else if let from { RefString(LocalizedStringResource("operation.banner.of", defaultValue: "\(label) of \(from)", bundle: .module)) }
            else if let onto { RefString(LocalizedStringResource("operation.banner.onto", defaultValue: "\(label) onto \(onto)", bundle: .module)) }
            else { RefString(verbatim: label) }
        case .cherryPick, .revert: commit.map { RefString(LocalizedStringResource("operation.banner.of", defaultValue: "\(label) of \($0)", bundle: .module)) } ?? RefString(verbatim: label)
        case .merge: onto.map { RefString(LocalizedStringResource("operation.banner.of", defaultValue: "\(label) of \($0)", bundle: .module)) } ?? RefString(verbatim: label)
        }
        let head = nameLimit == 0 ? RefString(verbatim: label) : full
        // Nothing ran yet while the rebase waits for its plan; git's count would read as progress.
        let step = progress.stop == .planning ? nil : progress.step.flatMap { step in progress.total.map { total in
            fit.compactStep ? RefString(LocalizedStringResource("operation.banner.stepCompact", defaultValue: "\(step)/\(total)", bundle: .module, comment: "Step of a running rebase when the banner is narrow: step and total.")) : RefString(LocalizedStringResource("operation.banner.step", defaultValue: "Step \(step) of \(total)", bundle: .module))
        } }
        // A stop that waits for the user leads, so a narrow banner still says why it waits. The parts are complete on their own and only listed.
        let stop: RefString? = switch (progress.stop, conflicts) {
        case let (.edit(commit, subject)?, 0): RefString(LocalizedStringResource("operation.banner.stoppedToEdit", defaultValue: "Stopped to edit \(Pill.abbreviatedCommit(commit)) “\(shortened(subject, to: nameLimit))”", bundle: .module))
        case let (.exec(command)?, 0): RefString(LocalizedStringResource("operation.banner.execFailed", defaultValue: "“\(command)” failed", bundle: .module))
        case (.planning?, _): RefString(LocalizedStringResource("operation.banner.planning", defaultValue: "Waiting for the plan", bundle: .module, comment: "An interactive rebase started and waits before its first step until the user edits and starts its todo list; Continue opens it."))
        default: nil
        }
        if let stop {
            return Description(head: head, state: RefString(marked: [stop, step].compactMap { $0 }.map(\.marked).joined(separator: " · ")))
        }
        let open: RefString? = conflicts > 0 ? RefString(LocalizedStringResource("operation.banner.conflicts", defaultValue: "\(conflicts) conflicts", bundle: .module)) : fit.dropsResolved ? nil : RefString(LocalizedStringResource("operation.banner.noConflicts", defaultValue: "no open conflicts", bundle: .module))
        return Description(head: head, state: RefString(marked: [step, open].compactMap { $0 }.map(\.marked).joined(separator: ", ")))
    }

    /// `text` with its middle replaced by "…" when it is longer than `limit` characters.
    private static func shortened(_ text: String, to limit: Int?) -> String {
        guard let limit, text.count > limit else { return text }
        let head = (limit + 1) / 2
        return String(text.prefix(head)) + "…" + String(text.suffix(max(limit - head, 1)))
    }

    /// The branch, remote branch or tag at a commit, or its short SHA; `limit` shortens the name as `describe` does.
    private func name(of sha: ObjectName, limit: Int? = nil) -> RefString {
        guard let ref = viewModel.state.snapshot.preferredRef(at: sha) else { return RefString(sha) }
        let kind: RefKind = ref.kind == .branch ? .branch : ref.kind == .tag ? .tag : .remoteBranch
        return RefString(Pill(text: Self.shortened(ref.shortName, to: limit), kind: kind))
    }

    enum Action { case `continue`, skip, abort }

    private func blocker(for action: Action, in state: CommandRules.State) -> CommandRules.Blocker? {
        if isRunning, let kind = state.operation { return .operationInProgress(kind) }
        switch action {
        case .continue: return CommandRules.continueOperation(state)
        case .skip, .abort: return CommandRules.abortOperation(state)
        }
    }

    /// Names what the operation works on: the rebased branch, the merged ref, or the commit a cherry-pick or revert stopped at.
    private func abortTitle(for progress: OperationProgress) -> RefString {
        let label = progress.kind.label
        let subject: RefString? = switch progress.kind {
        case .rebase: progress.branch.map { RefString($0) }
        case .merge: progress.commit.map { name(of: $0) }
        case .cherryPick, .revert: progress.commit.map { RefString($0) }
        }
        guard let subject = subject?.marked else {
            return RefString(LocalizedStringResource("operation.abort.title", defaultValue: "Abort \(label)?", bundle: .module, comment: "The argument is git's operation: Rebase, Cherry-pick, Revert or Merge."))
        }
        return RefString(LocalizedStringResource("operation.abort.titleOf", defaultValue: "Abort \(label) of \(subject)?", bundle: .module, comment: "The arguments are git's operation (Rebase, Cherry-pick, Revert or Merge) and the branch or commit it works on."))
    }

    /// The banner's one way forward, named after the state: open the conflicts, stage the files once all are resolved, continue, or skip a step the resolution left empty.
    private func performPrimary() {
        guard let progress = viewModel.state.operationProgress else { return }
        switch CommandRules.operationStep(viewModel.state.commandState, stop: progress.stop) {
        case .resolve: delegate?.operationBannerDidRequestResolve()
        case .markResolved: delegate?.operationBannerDidRequestMarkAllResolved()
        case .continue: perform(.continue)
        case .skip: perform(.skip)
        }
    }

    private func perform(_ action: Action) {
        guard let progress = viewModel.state.operationProgress, blocker(for: action, in: viewModel.state.commandState) == nil else { return }
        // A rebase that waits for its plan continues through the sheet, which runs the list the user leaves.
        if progress.stop == .planning, action != .abort {
            if action == .continue { delegate?.operationBannerDidRequestPlan() }
            return
        }
        let worktree = viewModel.state.worktree
        let kind = progress.kind
        let label = kind.label
        Task {
            if action == .abort {
                let title = abortTitle(for: progress)
                let abort = Confirmation<Bool>.Button(title: String(localized: "operation.abort.confirm", defaultValue: "Abort \(label)", bundle: .module, comment: "Button; the argument is git's operation: Rebase, Cherry-pick, Revert or Merge."), choice: true, isDestructive: true)
                let keep = Confirmation<Bool>.Button(title: String(localized: "operation.abort.keepResolving", defaultValue: "Keep resolving", bundle: .module), choice: nil)
                guard await prompter.confirm(Confirmation(title: title, buttons: [abort, keep])).isConfirmed else { return }
            }
            guard blocker(for: action, in: viewModel.state.commandState) == nil, viewModel.state.worktree.path == worktree.path, viewModel.state.operationProgress == progress else { return }
            isRunning = true
            update()
            defer {
                isRunning = false
                update()
            }
            let command = "git \(kind.command) --\(action == .continue ? "continue" : action == .skip ? "skip" : "abort")"
            do {
                let report: OperationReport? = try await viewModel.loader.repositoryContext.write(operation: command) {
                    switch action {
                    case .continue: return try await worktree.continueOperation(kind)
                    case .skip: return try await worktree.skipOperation(kind)
                    case .abort:
                        try await worktree.abortOperation(kind)
                        return nil
                    }
                }
                // Continuing a step that the resolution left empty skips it; the toast says so.
                let completedCommand = report?.skippedEmptyStep == true ? "git \(kind.command) --skip" : command
                await viewModel.loader.refresh(notes: [.command(completedCommand)], focus: .followHead)
                if let toast = report?.skippedStepsText { prompter.toast(toast) }
            } catch {
                let report = (error as? GitError).map { OperationReport(output: $0.stderr) }
                await viewModel.loader.refresh(notes: [], focus: .followHead)
                if let toast = report?.skippedStepsText { prompter.toast(toast) }
                if let gitError = error as? GitError, gitError.stoppedOnConflict {
                    let count = (try? await worktree.status())?.conflicted.count ?? 0
                    delegate?.operationBannerDidStopOnConflicts(kind, count: count)
                } else {
                    prompter.report(error, title: LocalizedStringResource("failure.operation.failed", defaultValue: "\(command) failed", bundle: .module))
                }
            }
        }
    }

    // MARK: - Commands

    /// Only while a rebase, cherry-pick, revert or merge waits; outside one these commands have nothing to act on and are not listed.
    func commands(_ state: CommandRules.State) -> [Command] {
        guard let kind = state.operation else { return [] }
        let label = kind.label
        let continueTitle = LocalizedStringResource("operation.command.continue", defaultValue: "Continue \(label)", bundle: .module)
        let continueKeywords = Command.searchWords(LocalizedStringResource("operation.command.continueKeywords", defaultValue: "continue, resume", bundle: .module))
        var commands = [Command(id: "operation.continue", title: continueTitle, keywords: continueKeywords, icon: .play, blocker: blocker(for: .continue, in: state), action: .run { [weak self] in self?.perform(.continue) })]

        if kind.canSkip {
            let skipTitle = LocalizedStringResource("operation.command.skip", defaultValue: "Skip \(label)", bundle: .module)
            let skipKeywords = Command.searchWords(LocalizedStringResource("operation.command.skipKeywords", defaultValue: "skip", bundle: .module))
            commands.append(Command(id: "operation.skip", title: skipTitle, keywords: skipKeywords, icon: .forward, blocker: blocker(for: .skip, in: state), action: .run { [weak self] in self?.perform(.skip) }))
        }

        let abortTitle = LocalizedStringResource("operation.command.abort", defaultValue: "Abort \(label)…", bundle: .module)
        let abortKeywords = Command.searchWords(LocalizedStringResource("operation.command.abortKeywords", defaultValue: "abort, cancel", bundle: .module))
        commands.append(Command(id: "operation.abort", title: abortTitle, keywords: abortKeywords, icon: .xmark, blocker: blocker(for: .abort, in: state), action: .run { [weak self] in self?.perform(.abort) }))
        return commands
    }
}

/// The running operation's strip: text on the left, Abort and the way forward on the right.
final class OperationBannerView: NSView {
    fileprivate var onPrimary: (() -> Void)?
    fileprivate var onSkip: (() -> Void)?
    fileprivate var onMarkAllResolved: (() -> Void)?
    fileprivate var onAbort: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    /// Step and conflict count; it gives way in its wording, never cut off.
    private let stateLabel = NSTextField(labelWithString: "")
    /// Takes the free width between the text and the actions.
    private let spacer = NSView()
    private let buttons = NSStackView()
    /// The operation's text gets exactly the width it was fitted to; the label's own measure of name pills runs short.
    private lazy var labelWidth = label.widthAnchor.constraint(equalToConstant: 0)
    /// Continue or Skip; Resolve Conflicts takes its place while conflicts are open.
    private lazy var primaryButton: NSButton = {
        let button = NSButton(title: "", target: self, action: #selector(primary))
        button.bezelStyle = .rounded
        return button
    }()
    /// Resolve Conflicts with Skip Commit and Mark all resolved in its menu: the system's split button.
    private lazy var resolveButton: NSComboButton = {
        let menu = NSMenu()
        menu.addItem(skipCommitItem)
        menu.addItem(markAllResolvedItem)
        skipCommitItem.target = self
        markAllResolvedItem.target = self
        markAllResolvedItem.toolTip = String(localized: "operation.banner.markAllResolvedIgnoringConflicts.toolTip", defaultValue: "Stages every conflicted file as it is (git add); their conflict markers stay in the files", bundle: .module, comment: "Tooltip of the banner menu item that marks every conflicted file resolved without resolving its conflicts")
        let button = NSComboButton(title: Self.resolveTitle.text, menu: menu, target: self, action: #selector(primary))
        button.style = .split
        return button
    }()
    private lazy var skipCommitItem = NSMenuItem(title: String(localized: "operation.banner.skipCommit", defaultValue: "Skip Commit", bundle: .module, comment: "Menu item of the Resolve button: leaves out the commit a rebase, cherry-pick or revert stopped at."), action: #selector(skip), keyEquivalent: "")
    private lazy var markAllResolvedItem = NSMenuItem(title: String(localized: "operation.banner.markAllResolvedIgnoringConflicts", defaultValue: "Mark all resolved, ignoring Conflicts", bundle: .module, comment: "Menu item of the banner's Resolve Conflicts button: stages every conflicted file as it is on disk, conflict markers included, like git add"), action: #selector(markAllResolved), keyEquivalent: "")
    private lazy var abortButton: NSButton = {
        let button = PushButton(String(localized: "operation.banner.abort", defaultValue: "Abort", bundle: .module, comment: "Aborts a rebase, cherry-pick, revert or merge."), role: .quietDestructive, size: .regular)
        button.target = self
        button.action = #selector(abortOperation)
        return button
    }()
    /// The banner floats over the history as a Liquid Glass capsule, tinted while conflicts are open.
    private let glass = NSGlassEffectView()
    private var step: CommandRules.OperationStep = .continue

    var text: String { RefText.plain(label.stringValue) + " · " + RefText.plain(stateLabel.stringValue) }

    private static let resolveTitle = LocalizedStringResource("operation.banner.resolveConflicts", defaultValue: "Resolve Conflicts", bundle: .module, comment: "Split button of the operation banner; opens the first conflicted file of a stopped rebase, cherry-pick, revert or merge.")
    private static let continueTitle = LocalizedStringResource("operation.banner.continue", defaultValue: "Continue", bundle: .module, comment: "Continues a rebase, cherry-pick, revert or merge.")
    private static let markResolvedTitle = LocalizedStringResource("conflict.markResolved", defaultValue: "Mark resolved", bundle: .module, comment: "Button that writes the result of a conflicted file and stages it")
    private static let skipTitle = LocalizedStringResource("operation.banner.skip", defaultValue: "Skip", bundle: .module, comment: "Skips the current step of a rebase, cherry-pick or revert, which the conflict resolution left empty.")

    init() {
        super.init(frame: .zero)
        label.font = Theme.bodyMedium
        label.textColor = Theme.ink
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stateLabel.font = Theme.bodyMedium
        stateLabel.textColor = Theme.ink
        stateLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        stateLabel.setContentHuggingPriority(.required, for: .horizontal)
        // The spacer takes the free width, so the actions sit at the right end, as in the diff header.
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        // The primary button keeps one width whatever its title says, so the banner does not jump between states.
        let width = Self.primaryWidth(primaryButton, resolveButton)
        for button in [primaryButton, resolveButton] as [NSControl] {
            button.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        resolveButton.isHidden = true
        // The way forward is the rightmost button and Abort stands left of it, as Cancel does in macOS dialogs.
        buttons.setViews([abortButton, resolveButton, primaryButton], in: .leading)
        buttons.spacing = Theme.OperationBanner.spacing
        buttons.setHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [label, stateLabel, spacer, buttons])
        row.distribution = .fill
        // Name pills make the operation's line taller than the state's; their text shares one baseline.
        row.alignment = .firstBaseline
        row.spacing = Theme.OperationBanner.spacing
        row.setHuggingPriority(.defaultLow, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        // The row is the glass's content, so the tint lies under the text and buttons, not over them.
        let content = NSView()
        content.addSubview(row)
        glass.contentView = content
        glass.cornerRadius = Theme.OperationBanner.radius
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        let inset = Theme.OperationBanner.inset
        let padding = Theme.OperationBanner.padding
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Theme.OperationBanner.height + 2 * inset),
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: padding),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -padding),
            row.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// The widest of the primary titles in English and German, so switching the language or the state never changes the banner's width.
    private static func primaryWidth(_ button: NSButton, _ combo: NSComboButton) -> CGFloat {
        let languages = ["en", "de"]
        func titles(_ resource: LocalizedStringResource) -> [String] {
            languages.map { language in
                var localized = resource
                localized.locale = Locale(identifier: language)
                return String(localized: localized)
            }
        }
        let plain = ([continueTitle, skipTitle, markResolvedTitle].flatMap(titles)).map { title in
            button.title = title
            return button.fittingSize.width
        }
        let split = titles(resolveTitle).map { title in
            combo.title = title
            return combo.fittingSize.width
        }
        return ceil((plain + split).max() ?? 0)
    }

    /// The banner's text for how far it gives way.
    private var describe: ((OperationBannerController.Fit) -> OperationBannerController.Description)?

    fileprivate func show(text: @escaping (OperationBannerController.Fit) -> OperationBannerController.Description, step: CommandRules.OperationStep, canSkip: Bool, isEnabled: Bool) {
        describe = text
        self.step = step
        label.toolTip = text(OperationBannerController.Fit()).head.plain
        shownFit = nil
        fitText()
        let resolving = step == .resolve
        glass.tintColor = resolving ? Theme.persimmon.withAlphaComponent(Theme.OperationBanner.warningTint) : nil
        resolveButton.isHidden = !resolving
        primaryButton.isHidden = resolving
        let title = switch step {
        case .skip: Self.skipTitle
        case .markResolved: Self.markResolvedTitle
        case .continue, .resolve: Self.continueTitle
        }
        primaryButton.title = title.text
        resolveButton.title = Self.resolveTitle.text
        resolveButton.isEnabled = isEnabled
        skipCommitItem.isHidden = !canSkip
        skipCommitItem.isEnabled = isEnabled
        markAllResolvedItem.isEnabled = isEnabled
        primaryButton.isEnabled = isEnabled
        abortButton.isEnabled = isEnabled
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        fitText()
    }

    /// The fullest text that fits the width left of the actions; otherwise names and wording give way step by step before the text is cut off.
    private func fitText() {
        guard let describe, let font = label.font, let stateFont = stateLabel.font else { return }
        // Worked out from the banner's own width, so it does not depend on an earlier pass.
        let inner = bounds.width - 2 * (Theme.OperationBanner.inset + Theme.OperationBanner.padding)
        let width = inner - buttons.fittingSize.width - 3 * Theme.OperationBanner.spacing
        func measure(_ fit: OperationBannerController.Fit) -> (description: OperationBannerController.Description, head: CGFloat, state: CGFloat) {
            let text = describe(fit)
            return (text, ceil(RefText.attributed(text.head, font: font).size().width) + Theme.Space.xs, ceil(RefText.attributed(text.state, font: stateFont).size().width) + Theme.Space.xs)
        }
        let steps = OperationBannerController.Fit.steps
        let fit = bounds.width == 0 ? steps[0] : steps.first { let m = measure($0); return m.head + m.state <= width } ?? steps[steps.count - 1]
        let fitted = measure(fit)
        labelWidth.constant = max(min(fitted.head, width - fitted.state), 0)
        labelWidth.isActive = bounds.width > 0
        guard fit != shownFit else { return }
        shownFit = fit
        label.setText(fitted.description.head)
        stateLabel.setText(fitted.description.state)
        // The shorter or longer text changes what the labels need; the next pass places them.
        needsLayout = true
    }

    private var shownFit: OperationBannerController.Fit?

    @objc private func primary() { onPrimary?() }
    @objc private func skip() { onSkip?() }
    @objc private func markAllResolved() { onMarkAllResolved?() }
    @objc private func abortOperation() { onAbort?() }
}
