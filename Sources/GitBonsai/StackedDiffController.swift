import GitBonsaiCore
import AppKit
import GitEngine

/// Several selected files in the history pane: their diffs one below the other in one scroll view, or for too many files only their count.
/// A bar on top names the count and offers what fits every file: stage, unstage or discard them all, and close (also Esc), which brings the graph back.
/// Each file is an embedded `DiffViewController`, so whatever a single diff can show, a stacked one shows too.
@MainActor
final class StackedDiffController {
    let view = NSView()
    var onClose: (() -> Void)?
    var onFilesMoved: (([FileSelection: FileSelection]) -> Void)?
    private(set) var files: [FileSelection] = []
    var wrapsLines = false {
        didSet {
            bar.toggles.set(.wrapping, on: wrapsLines)
            wrapParts()
        }
    }
    /// One part per file, in the order of `files`.
    private var entries: [(file: FileSelection, part: DiffViewController)] = []
    var parts: [DiffViewController] { entries.map(\.part) }
    /// Runs once the parts show their first read.
    private var ready: (() -> Void)?

    private let staging: StagingUseCase
    /// Reads every file of the stack together and holds the settings of each; the diff for one file uses the same one.
    private(set) var model: DiffViewModel
    let bar = StackedDiffBar()
    private let scroll = NSScrollView()
    private let stack = NSStackView()
    private let countState = EmptyStateView()
    private let observers = NotificationObservers()

    init(staging: StagingUseCase, model: DiffViewModel) {
        self.staging = staging
        self.model = model
        bar.onClose = { [weak self] in self?.onClose?() }
        bar.onAction = { [weak self] action in self?.run(action) }
        layout()
    }

    private func layout() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.Diff.stackedGap
        let document = StackDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.surface1
        // The files' hunks do not scroll vertically themselves, so their pinned headers follow the stack.
        scroll.contentView.postsBoundsChangedNotifications = true
        observers.observe(NSView.boundsDidChangeNotification, object: scroll.contentView) { [weak self] in self?.parts.forEach { $0.hunks.updateStickyHeader() } }
        scroll.contentView.postsFrameChangedNotifications = true
        observers.observe(NSView.frameDidChangeNotification, object: scroll.contentView) { [weak self] in self?.wrapParts() }
        for subview in [bar, scroll, countState] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: Theme.Diff.headerHeight),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            countState.topAnchor.constraint(equalTo: bar.bottomAnchor),
            countState.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            countState.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            countState.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
    }

    // MARK: Showing

    /// The stack is in place once every file's diff is read, so it never shows half filled.
    func show(_ selections: [FileSelection], ready: (() -> Void)? = nil) {
        let isSame = selections == files
        files = selections
        bar.show(count: selections.count, actions: sharedActions(of: selections))
        if !isSame { clearParts() }
        let stacks = selections.count <= Theme.Diff.maximumStacked
        scroll.isHidden = !stacks
        countState.isHidden = stacks
        guard stacks else {
            model.select(selections)
            countState.show(EmptyStateView.Content(title: String(localized: "diff.stack.count", defaultValue: "\(selections.count) files selected", bundle: .module), detail: [String(localized: "diff.stack.tooMany", defaultValue: "Too many to show their diffs one below the other", bundle: .module)]))
            ready?()
            return
        }
        if let ready { self.ready = ready }
        model.onEvent = { [weak self] event in self?.handle(event) }
        if !isSame {
            for file in selections {
                let part = DiffViewController(staging: staging, model: model, placement: .stack)
                part.wrapping = wrapping
                entries.append((file, part))
                stack.addArrangedSubview(part.view)
                part.view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            scroll.contentView.scroll(to: .zero)
        }
        model.show(selections)
    }

    func reload() {
        model.reload()
    }

    private func handle(_ event: DiffViewModel.Event) {
        switch event {
        case .read(let update):
            remove(entries.filter { update.gone.contains($0.file) }.map(\.part))
            if !update.moved.isEmpty {
                entries = entries.map { (update.moved[$0.file] ?? $0.file, $0.part) }
                files = files.map { update.moved[$0] ?? $0 }
                onFilesMoved?(update.moved)
            }
            for (file, part) in entries {
                if let result = update.results[file] { part.apply(result, of: file, scroll: update.scrolls[file] ?? .keep) }
            }
            let ready = self.ready
            self.ready = nil
            ready?()
        case .syntax(let file, let syntax):
            entries.first { $0.file == file }?.part.applySyntax(syntax, of: file)
        // Stacked files offer no blame.
        case .blame: break
        }
    }

    func close() {
        model.close()
        clear()
    }

    /// One file shows alone instead, as a diff or a conflict. The model lets go of the stack's files, so the one it goes on with starts at the top, and keeps their settings.
    func handOver() {
        guard !files.isEmpty else { return }
        model.select(files)
        clear()
    }

    private func clear() {
        clearParts()
        files = []
    }

    /// The tab shows another worktree: the stack closes and new files read from the new one.
    func use(_ newModel: DiffViewModel) {
        close()
        model = newModel
    }

    private func clearParts() {
        entries.forEach { $0.part.view.removeFromSuperview() }
        entries = []
        ready = nil
    }

    /// Takes several parts out at once, so the stack, the bar and the file list's selection change once rather than once per file.
    private func remove(_ gone: [DiffViewController]) {
        let removed = entries.filter { entry in gone.contains { $0 === entry.part } }
        guard !removed.isEmpty else { return }
        let goneFiles = removed.map(\.file)
        removed.forEach { $0.part.view.removeFromSuperview() }
        entries.removeAll { entry in gone.contains { $0 === entry.part } }
        files.removeAll { goneFiles.contains($0) }
        bar.show(count: files.count, actions: sharedActions(of: files))
        // The file list, updated with the same status, keeps the remaining files selected or chooses what follows them.
    }

    // MARK: Wrapping

    /// The files take the stack's width from here and not from their own views: a file whose height changes while its views are being laid out would keep them at the old height.
    private var wrapping: TextViewer.Wrapping { wrapsLines ? .width(scroll.contentView.bounds.width) : .none }

    /// Wraps every file at the width there is now, or not at all; what is at the top of the view stays there.
    private func wrapParts() {
        guard parts.contains(where: { $0.wrapping != wrapping }) else { return }
        let top = topAnchor()
        parts.forEach { $0.wrapping = wrapping }
        guard let top else { return }
        let last = max(0, parts.reduce(-stack.spacing) { $0 + $1.fittedHeight + stack.spacing } - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(top(), 0), last)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The top of a file's diff in the document, from the heights above it: the views take new ones only at the next layout.
    private func top(of part: DiffViewController) -> CGFloat {
        parts.prefix { $0 !== part }.reduce(0) { $0 + $1.fittedHeight + stack.spacing }
    }

    /// What is at the top of the view now, as a question for where it is later.
    private func topAnchor() -> (() -> CGFloat)? {
        let y = scroll.contentView.bounds.minY
        guard let part = parts.last(where: { top(of: $0) <= max(y, 0) }) else { return nil }
        let anchor = part.anchor(at: y - top(of: part))
        return { self.top(of: part) + anchor() }
    }

    // MARK: Actions

    /// What fits every file: working directory files that all have unstaged changes, or that are all staged.
    private func sharedActions(of files: [FileSelection]) -> [StackedDiffBar.Action] {
        let state = staging.fileKeyState(for: files)
        var actions: [StackedDiffBar.Action] = []
        if CommandRules.discardFiles(state) == nil { actions.append(.discard) }
        if CommandRules.stageFiles(state) == nil { actions.append(.stage) }
        if CommandRules.unstageFiles(state) == nil { actions.append(.unstage) }
        return actions
    }

    private func run(_ action: StackedDiffBar.Action) {
        let paths = files.map(\.path)
        switch action {
        case .stage: staging.stage(paths)
        case .unstage: staging.unstage(paths)
        case .discard: staging.discard(files)
        }
    }

}

/// The bar above stacked diffs: how many files, wrapping, the actions they share, and close.
final class StackedDiffBar: BarView {
    enum Action { case stage, unstage, discard }

    var onClose: (() -> Void)?
    var onAction: ((Action) -> Void)?
    private let title = NSTextField(labelWithString: "")
    private let buttons = NSStackView()
    let toggles = DiffToggles([.wrapping])
    let close = NSButton()
    private var actions: [Action] = []

    init() {
        super.init(edge: .bottom)
        title.font = Theme.bodyStrong
        title.textColor = Theme.ink
        let closeSymbol = NSImage.SymbolConfiguration(pointSize: Theme.Icon.small, weight: .medium)
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "diff.toolbar.close", defaultValue: "Close", bundle: .module))?.withSymbolConfiguration(closeSymbol)
        close.bezelStyle = .rounded
        close.toolTip = String(localized: "diff.toolbar.closeToolTip", defaultValue: "Close (Esc)", bundle: .module)
        close.target = self
        close.action = #selector(closePressed(_:))
        close.keyEquivalent = "\u{1b}"
        buttons.orientation = .horizontal
        buttons.spacing = Theme.Space.s
        let trailing = NSStackView(views: [toggles, buttons, close])
        trailing.orientation = .horizontal
        trailing.spacing = Theme.Space.m
        for view in [title, trailing] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.m),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.m),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -Theme.Space.m),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(count: Int, actions: [Action]) {
        title.stringValue = String(localized: "diff.stack.count", defaultValue: "\(count) files selected", bundle: .module)
        self.actions = actions
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, action) in actions.enumerated() {
            let button = NSButton(title: Self.title(of: action), target: self, action: #selector(actionPressed(_:)))
            button.bezelStyle = .rounded
            button.tag = index
            buttons.addArrangedSubview(button)
        }
    }

    private static func title(of action: Action) -> String {
        switch action {
        case .stage: String(localized: "diff.stack.stage", defaultValue: "Stage files", bundle: .module)
        case .unstage: String(localized: "diff.stack.unstage", defaultValue: "Unstage files", bundle: .module)
        case .discard: String(localized: "files.menu.discard", defaultValue: "Discard…", bundle: .module)
        }
    }

    @objc private func actionPressed(_ sender: NSButton) {
        guard actions.indices.contains(sender.tag) else { return }
        onAction?(actions[sender.tag])
    }

    @objc private func closePressed(_ sender: Any?) { onClose?() }
}

/// Stacks from the top, so a short stack sits under the bar.
private final class StackDocumentView: NSView {
    override var isFlipped: Bool { true }
}
