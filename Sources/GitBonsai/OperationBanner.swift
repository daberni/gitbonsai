import GitBonsaiCore
import AppKit
import GitEngine

@MainActor
protocol OperationBannerDelegate: AnyObject {
    func operationBannerDidRequestAmend()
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
        view.onContinue = { [weak self] in self?.perform(.continue) }
        view.onSkip = { [weak self] in self?.perform(.skip) }
        view.onAbort = { [weak self] in self?.perform(.abort) }
        view.onAmend = { [weak self] in self?.delegate?.operationBannerDidRequestAmend() }
    }

    func update() {
        guard let progress = viewModel.state.operationProgress else {
            setHidden(true)
            return
        }
        let conflicts = viewModel.state.status?.conflicted.count ?? 0
        // A merge names what it brings in, a rebase where it replays onto.
        let target = progress.kind == .merge ? progress.commit : progress.onto
        let state = viewModel.state.commandState
        view.show(text: { [weak self] limit in Self.describe(progress, conflicts: conflicts, ontoName: target.map { self?.name(of: $0, limit: limit) ?? RefString(marked: $0.pill.marked) }, nameLimit: limit) }, conflicts: conflicts, canContinue: blocker(for: .continue, in: state) == nil, canSkip: progress.kind.canSkip && progress.stop != .planning, canAmend: progress.isEditStop, isEnabled: blocker(for: .abort, in: state) == nil)
        setHidden(false)
    }

    private func setHidden(_ hidden: Bool) {
        view.isHidden = hidden
        onVisibilityChange?(hidden)
    }

    /// What the banner says: the operation, which may shorten, and its state, which always shows whole.
    struct Description {
        /// "Rebase of feature onto main"
        let head: RefString
        /// "Step 3 of 7, 2 conflicts", or at an edit stop "Stopped to edit 1a2b3c4 “Subject” · Step 3 of 7"
        let state: RefString
    }

    /// The operation's name is git's own word and stays the same in every language.
    /// `nameLimit` shortens branch names and the subject in their middle, so a narrow banner gives up names before it cuts the operation off; 0 leaves only the operation's name.
    static func describe(_ progress: OperationProgress, conflicts: Int, ontoName: RefString?, nameLimit: Int? = nil) -> Description {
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
        let step = progress.stop == .planning ? nil : progress.step.flatMap { step in progress.total.map { RefString(LocalizedStringResource("operation.banner.step", defaultValue: "Step \(step) of \($0)", bundle: .module)) } }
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
        let open = conflicts == 0 ? RefString(LocalizedStringResource("operation.banner.noConflicts", defaultValue: "no open conflicts", bundle: .module)) : RefString(LocalizedStringResource("operation.banner.conflicts", defaultValue: "\(conflicts) conflicts", bundle: .module))
        return Description(head: head, state: RefString(marked: ([step].compactMap { $0 } + [open]).map(\.marked).joined(separator: ", ")))
    }

    /// `text` with its middle replaced by "…" when it is longer than `limit` characters.
    static func shortened(_ text: String, to limit: Int?) -> String {
        guard let limit, text.count > limit else { return text }
        let head = (limit + 1) / 2
        return String(text.prefix(head)) + "…" + String(text.suffix(max(limit - head, 1)))
    }

    /// The branch, remote branch or tag at a commit, or its short SHA; `limit` shortens the name as `describe` does.
    func name(of sha: ObjectName, limit: Int? = nil) -> RefString {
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

    func perform(_ action: Action) {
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
                let title = String(localized: "operation.abort.title", defaultValue: "Abort \(label)?", bundle: .module, comment: "The argument is git's operation: Rebase, Cherry-pick, Revert or Merge.")
                let abort = Confirmation<Bool>.Button(title: String(localized: "operation.abort.confirm", defaultValue: "Abort \(label)", bundle: .module, comment: "Button; the argument is git's operation: Rebase, Cherry-pick, Revert or Merge."), choice: true, isDestructive: true)
                let keep = Confirmation<Bool>.Button(title: String(localized: "operation.abort.keepResolving", defaultValue: "Keep resolving", bundle: .module), choice: nil)
                guard await prompter.confirm(Confirmation(title: RefString(verbatim: title), buttons: [abort, keep])).isConfirmed else { return }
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
        var commands = [Command(id: "operation.continue", title: continueTitle, keywords: continueKeywords, glyph: .symbol("play"), blocker: blocker(for: .continue, in: state), action: .run { [weak self] in self?.perform(.continue) })]

        if kind.canSkip {
            let skipTitle = LocalizedStringResource("operation.command.skip", defaultValue: "Skip \(label)", bundle: .module)
            let skipKeywords = Command.searchWords(LocalizedStringResource("operation.command.skipKeywords", defaultValue: "skip", bundle: .module))
            commands.append(Command(id: "operation.skip", title: skipTitle, keywords: skipKeywords, glyph: .symbol("forward"), blocker: blocker(for: .skip, in: state), action: .run { [weak self] in self?.perform(.skip) }))
        }

        let abortTitle = LocalizedStringResource("operation.command.abort", defaultValue: "Abort \(label)…", bundle: .module)
        let abortKeywords = Command.searchWords(LocalizedStringResource("operation.command.abortKeywords", defaultValue: "abort, cancel", bundle: .module))
        commands.append(Command(id: "operation.abort", title: abortTitle, keywords: abortKeywords, glyph: .glyph(.xmark), blocker: blocker(for: .abort, in: state), action: .run { [weak self] in self?.perform(.abort) }))
        return commands
    }
}

/// The running operation's strip: text on the left, the actions on the right.
final class OperationBannerView: NSView {
    var onContinue: (() -> Void)?
    var onSkip: (() -> Void)?
    var onAbort: (() -> Void)?
    var onAmend: (() -> Void)?

    private let glyph = NSImageView()
    private let label = NSTextField(labelWithString: "")
    /// Step and conflict count: never shortened, the operation's names give way first.
    private let stateLabel = NSTextField(labelWithString: "")
    /// Takes the free width between the text and the actions.
    private let spacer = NSView()
    private let buttons = NSStackView()
    /// The operation's text gets exactly the width it was fitted to; the label's own measure of name pills runs short.
    private lazy var labelWidth = label.widthAnchor.constraint(equalToConstant: 0)
    private(set) lazy var amendButton = button(String(localized: "operation.banner.amend", defaultValue: "Amend Commit…", bundle: .module), #selector(amendCommit))
    private(set) lazy var continueButton = button(String(localized: "operation.banner.continue", defaultValue: "Continue", bundle: .module, comment: "Continues a rebase, cherry-pick, revert or merge."), #selector(continueOperation))
    private(set) lazy var skipButton = button(String(localized: "operation.banner.skip", defaultValue: "Skip", bundle: .module, comment: "Skips the current step of a rebase, cherry-pick or revert."), #selector(skipOperation))
    private(set) lazy var abortButton = button(String(localized: "operation.banner.abort", defaultValue: "Abort", bundle: .module, comment: "Aborts a rebase, cherry-pick, revert or merge."), #selector(abortOperation))
    /// The banner floats over the history as a Liquid Glass capsule; its glyph tells a running operation from one stopped at conflicts.
    private let glass = NSGlassEffectView()

    var text: String { RefText.plain(label.stringValue) + " · " + RefText.plain(stateLabel.stringValue) }

    init() {
        super.init(frame: .zero)
        label.font = Theme.bodyMedium
        label.textColor = Theme.ink
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stateLabel.font = Theme.bodyMedium
        stateLabel.textColor = Theme.ink
        stateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        stateLabel.setContentHuggingPriority(.required, for: .horizontal)
        // The spacer takes the free width, so the actions sit at the right end, as in the diff header.
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        glyph.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: Theme.Icon.regular, weight: .medium)
        // The way forward is the rightmost button and Abort stands left of it, as Cancel does in macOS dialogs.
        buttons.setViews([amendButton, skipButton, abortButton, continueButton], in: .leading)
        buttons.spacing = Theme.OperationBanner.spacing
        buttons.setHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [glyph, label, stateLabel, spacer, buttons])
        row.distribution = .fill
        // Name pills make the operation's line taller than the state's; their text shares one baseline.
        row.alignment = .firstBaseline
        row.spacing = Theme.OperationBanner.spacing
        row.setHuggingPriority(.defaultLow, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        glass.cornerRadius = Theme.OperationBanner.radius
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        addSubview(row)
        let inset = Theme.OperationBanner.inset
        let padding = Theme.OperationBanner.padding
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Theme.OperationBanner.height + 2 * inset),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset + padding),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(inset + padding)),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// The banner's text for a limit on the length of names, nil for full names.
    private var describe: ((Int?) -> OperationBannerController.Description)?

    func show(text: @escaping (Int?) -> OperationBannerController.Description, conflicts: Int, canContinue: Bool, canSkip: Bool, canAmend: Bool, isEnabled: Bool) {
        describe = text
        let full = text(nil)
        label.toolTip = full.head.plain
        stateLabel.setText(full.state)
        shownHead = nil
        fitText()
        let hasConflicts = conflicts > 0
        glyph.image = NSImage(systemSymbolName: hasConflicts ? "exclamationmark.triangle.fill" : "arrow.triangle.branch", accessibilityDescription: nil)
        glyph.contentTintColor = hasConflicts ? Theme.persimmon : Theme.clay
        continueButton.isEnabled = canContinue
        skipButton.isEnabled = isEnabled
        skipButton.isHidden = !canSkip
        abortButton.isEnabled = isEnabled
        amendButton.isHidden = !canAmend
        amendButton.isEnabled = isEnabled
        amendButton.toolTip = String(localized: "operation.banner.amendToolTip", defaultValue: "Opens the commit form with amend; then Continue", bundle: .module)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        fitText()
    }

    /// Full names when they fit the width left of the state; otherwise names shortened step by step before the text is cut off.
    private func fitText() {
        guard let describe, let font = label.font else { return }
        // The width left once the glyph, the state and the visible actions have theirs, worked out from the banner's own width so it does not depend on an earlier pass.
        let visible = [glyph, label, stateLabel, spacer, buttons].filter { !$0.isHidden }
        let inner = bounds.width - 2 * (Theme.OperationBanner.inset + Theme.OperationBanner.padding)
        let width = inner - glyph.fittingSize.width - stateLabel.fittingSize.width - buttons.fittingSize.width - CGFloat(visible.count - 1) * Theme.OperationBanner.spacing
        let heads = Self.nameLimits.lazy.map { describe($0).head }
        let fitting = bounds.width == 0 ? describe(nil).head : heads.first { RefText.attributed($0, font: font).size().width <= width } ?? describe(Self.nameLimits.last ?? nil).head
        let needed = ceil(RefText.attributed(fitting, font: font).size().width) + Theme.Space.xs
        labelWidth.constant = max(min(needed, width), 0)
        labelWidth.isActive = bounds.width > 0
        guard fitting.marked != shownHead?.marked else { return }
        shownHead = fitting
        label.setText(fitting)
        // The shorter or longer text changes what the label needs; the next pass places it.
        needsLayout = true
    }

    private var shownHead: RefString?
    private static let nameLimits: [Int?] = [nil, 32, 24, 16, 10, 6, 0]

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    @objc private func continueOperation() { onContinue?() }
    @objc private func skipOperation() { onSkip?() }
    @objc private func abortOperation() { onAbort?() }
    @objc private func amendCommit() { onAmend?() }
}
