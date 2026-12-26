import GitBonsaiCore
import AppKit
import GitEngine

/// The conflict view of one unmerged file, shown in the history pane in place of the graph like a diff.
/// A text conflict shows the file unified: changes of one side are in it already, each open conflict shows ours above theirs with links to take ours, theirs, both or the word merge.
/// "Resolve…" opens the three columns in their own window, on the same decisions, or the merge tool chosen in the settings; "Mark resolved" in the pane or the window writes the result and stages it.
/// A file already resolved on disk, by an editor or by rerere, shows as it is there against ours, to mark resolved or to bring its conflict back.
/// Other conflicts offer whole sides or deleting the file, which act at once. Decisions not yet marked resolved survive closing the view while the file's stages stay the same.
@MainActor
final class ConflictViewController: NSObject, CommandProvider {
    let view = NSView()
    let header = ConflictHeaderView(mode: .pane)
    var onClose: (() -> Void)?
    /// The path no longer has a conflict, resolved here, in a merge window or in the merge tool; the status is read again already.
    var onResolved: ((String) -> Void)?

    var onFilesDidChange: (() -> Void)?

    private let resolver: ConflictResolutionUseCase
    private let tools: ConflictToolsUseCase
    private var model: ConflictModel
    private let prompter: any Prompting
    private let settings: AppSettings
    private let state: RepositoryState
    private let scroll = NSScrollView()
    private let content = FlippedStack()
    let unified = UnifiedConflictView()
    let fileView = ConflictFileView()
    private(set) var conflict: Conflict?
    private(set) var session: ConflictSession?
    private(set) var choiceView: ConflictChoiceView?
    private var observation: UUID?
    /// The tool `git mergetool --gui` opens in this repository; nil when git names none.
    private(set) var mergeTool: String?
    private let observers = NotificationObservers()
    /// The conflict being loaded and what runs once it is in place.
    private var pending: (path: String, ready: (() -> Void)?)?
    /// Sessions with decisions not yet marked resolved, per path and stages; a merge window shares the one of its file.
    private var sessions: [String: ConflictSession] = [:]
    private(set) var windows: [String: MergeWindowController] = [:]
    private let diffPreferences: DiffPreferences

    var path: String? { conflict?.path }

    init(context: TabContext, resolver: ConflictResolutionUseCase, tools: ConflictToolsUseCase) {
        self.resolver = resolver
        self.tools = tools
        state = context.model.state
        model = ConflictModel(worktree: state.worktree)
        prompter = context.prompter
        settings = context.settings
        diffPreferences = DiffPreferences(defaults: context.app.persistence.defaults)
        super.init()
        model.onEvent = { [weak self] event in self?.handle(event) }
        header.onBack = { [weak self] in self?.close(); self?.onClose?() }
        header.onPrevious = { [weak self] in self?.go(by: -1) }
        header.onNext = { [weak self] in self?.go(by: 1) }
        header.onResolve = { [weak self] in self?.resolve() }
        header.onOpenWindow = { [weak self] in self?.openWindow() }
        header.onOpenMergeTool = { [weak self] in if let path = self?.path { self?.openMergeTool(for: path) } }
        header.onMarkResolvedIgnoringConflicts = { [weak self] in if let path = self?.path { self?.run(.markResolved([path]), for: path) } }
        header.onFileAction = { [weak self] action in self?.perform(action) }
        header.onMergeWords = { [weak self] in if self?.session?.mergeAllWords() == false { NSSound.beep() } }
        header.onMarkResolved = { [weak self] in
            guard let self else { return }
            if let session { markResolved(session) } else if let path { run(.markResolved([path]), for: path) }
        }
        header.onRestoreMarkers = { [weak self] in if let path = self?.path { self?.run(.restoreMarkers([path]), for: path) } }
        unified.onLink = { [weak self] link in self?.follow(link) }
        layout()
        wrapFile()
        observers.observe(AppSettings.didChange, object: settings) { [weak self] in
            self?.updateResolveButton()
            self?.wrapFile()
        }
    }

    /// The merge tool "Resolve…" opens: only when the settings choose one over the merge window and git names one here.
    var resolvingTool: String? {
        guard settings.conflictResolver == .mergeTool else { return nil }
        if case .binary? = conflict?.content { return nil }
        return mergeTool
    }

    private func wrapFile() {
        fileView.viewer.wrapping = settings.wrapsLines ? .view : .none
    }

    private func updateResolveButton() {
        let isBinary = conflict?.content == .binary
        header.showResolveTool(resolvingTool, mergeTool: mergeTool, mergeToolBlocker: tools.mergeToolBlocker(for: path, isBinary: isBinary).map { String(localized: $0) })
        header.resolve.isEnabled = resolvingTool == nil || path.map(tools.isMerging) != true
    }

    private func layout() {
        scroll.documentView = content
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.surface0
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = Theme.Conflict.cardGap
        content.edgeInsets = NSEdgeInsets(top: Theme.Conflict.padding, left: Theme.Conflict.padding, bottom: Theme.Conflict.padding, right: Theme.Conflict.padding)
        content.translatesAutoresizingMaskIntoConstraints = false
        for subview in [header, scroll, unified, fileView] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Theme.Conflict.headerHeight),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            unified.topAnchor.constraint(equalTo: header.bottomAnchor),
            unified.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            unified.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            unified.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            fileView.topAnchor.constraint(equalTo: header.bottomAnchor),
            fileView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            fileView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            fileView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.topAnchor.constraint(equalTo: clip.topAnchor),
            content.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            content.widthAnchor.constraint(equalTo: clip.widthAnchor),
        ])
    }

    // MARK: Loading

    /// Reads the conflict and only then replaces what is shown; `ready` runs once it is in place. A path that is no longer unmerged counts as resolved; any other failure is reported with Retry and keeps what is shown.
    func show(path: String, ready: (() -> Void)? = nil) {
        pending = (path, ready)
        model.show(path: path, isResolved: isResolved(path))
    }

    private func isResolved(_ path: String) -> Bool {
        state.status?.resolvedConflicts.contains { $0.path == path } == true
    }

    private func handle(_ event: ConflictModel.Event) {
        switch event {
        case .loaded(let conflict, let mergeTool, let changes):
            self.mergeTool = mergeTool
            let ready = pending?.ready
            pending = nil
            // A resolved file is read again after every change in the working tree; unchanged, it keeps its place.
            if conflict != self.conflict { build(conflict, changes: changes) }
            updateResolveButton()
            ready?()
        case .noConflict(let path):
            pending = nil
            onResolved?(path)
        case .failed(let path, let error):
            let ready = pending?.ready
            pending = nil
            let retry = FailureAction(title: String(localized: "failure.action.retry", defaultValue: "Retry", bundle: .module), choice: { [weak self] in self?.show(path: path, ready: ready) })
            prompter.report(error, title: LocalizedStringResource("failure.conflict.notRead", defaultValue: "Conflict could not be read", bundle: .module), actions: [retry])
        case .resolved(let path):
            resolved(path)
        }
    }

    /// The history moved on or the view closed: a conflict still loading must not appear. Decisions stay with their session; a merge window stays open.
    /// The tab shows another worktree: the conflict closes, and the decisions and merge windows of the old one go with it.
    func use(_ newModel: ConflictModel) {
        close()
        model.onEvent = nil
        sessions = [:]
        windows.values.forEach { $0.close() }
        windows = [:]
        model = newModel
        newModel.onEvent = { [weak self] event in self?.handle(event) }
    }

    func close() {
        model.cancel()
        pending = nil
        detach()
        conflict = nil
    }

    /// After the working tree or index changed elsewhere: once the path has no conflict left, the view gives way. A file resolved on disk, or no longer so, is read again; otherwise the view stays as it is, decisions included.
    func reload() {
        if let pending { return show(path: pending.path, ready: pending.ready) }
        guard let conflict else { return }
        let showsResolution = if case .resolved = conflict.content { true } else { false }
        if showsResolution || isResolved(conflict.path) { show(path: conflict.path) } else { model.checkResolved(conflict.path) }
    }

    private func build(_ conflict: Conflict, changes: FileDiff?) {
        detach()
        self.conflict = conflict
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        choiceView = nil
        switch conflict.content {
        case .text(let document):
            let session = session(for: conflict, document: document)
            model.findWordMerges(for: session)
            self.session = session
            observation = session.observe { [weak self] in self?.showSession() }
            showOnly(unified)
            header.show(path: conflict.path, kind: conflict.kind, content: .text(changes: session.resolution.changes.count))
            showSession()
        case .resolved:
            // Its result would replace the resolution.
            windows[conflict.path]?.close()
            fileView.show(conflict, changes: changes)
            showOnly(fileView)
            header.show(path: conflict.path, kind: conflict.kind, content: .resolved)
        case .oneSided:
            // Shown like a diff of the deletion; the bar's Resolve… menu keeps or deletes the file.
            fileView.show(conflict, changes: changes)
            showOnly(fileView)
            let deleted = conflict.keptSide.map { ConflictHeaderView.DeletedFile(keptSide: $0, explanation: state.conflictSides.explanation(of: conflict).plain) }
            header.show(path: conflict.path, kind: conflict.kind, content: deleted.map { .deletedFile($0) } ?? .wholeSides)
        case .binary, .none:
            let card = ConflictChoiceView(conflict: conflict, sides: state.conflictSides)
            card.onAction = { [weak self] action in self?.perform(action) }
            choiceView = card
            content.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -2 * Theme.Conflict.padding).isActive = true
            showOnly(scroll)
            header.show(path: conflict.path, kind: conflict.kind, content: .wholeSides)
        }
        scrollToTop()
    }

    private func showOnly(_ shown: NSView) {
        for view in [scroll, unified, fileView] as [NSView] { view.isHidden = view !== shown }
    }

    private func detach() {
        if let observation { session?.stopObserving(observation) }
        observation = nil
        session = nil
    }

    private func showSession() {
        guard let session else { return }
        unified.show(session)
        header.showProgress(open: session.resolution.openConflicts, mergeable: session.openWordMerges?.count)
    }

    /// The session of a conflicted text file, the one the view shows it with; a word merge from a menu keeps its progress here.
    func session(for conflict: Conflict, document: MergeDocument) -> ConflictSession {
        let key = Self.key(for: conflict)
        if let session = sessions[key] { return session }
        let session = ConflictSession(conflict: conflict, document: document, sides: state.conflictSides, states: [])
        sessions[key] = session
        return session
    }

    /// Word-merges `paths` through the sessions the view shows; resolved files leave the view like after "Mark as resolved".
    func mergeWords(in paths: [String]) async throws -> [String] {
        let merged = try await resolver.mergeWords(in: paths) { session(for: $0, document: $1) }
        merged.forEach(resolved)
        return merged
    }

    private static func key(for conflict: Conflict) -> String {
        [conflict.path, conflict.stages.ours?.oid.rawValue, conflict.stages.theirs?.oid.rawValue].map { $0 ?? "-" }.joined(separator: "\0")
    }

    /// A file opens at its top left, whatever the previous one was scrolled to.
    func scrollToTop() {
        view.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        unified.scrollToTop()
    }

    // MARK: Navigation and links

    private func go(by step: Int) {
        guard let session else { return }
        guard let target = session.conflict(from: session.current, by: step) else { NSSound.beep(); return }
        session.current = target
        unified.reveal(target)
    }

    /// `take/<change>/ours|theirs|both`, `merge/<change>` or `reopen/<change>` from an action row.
    func follow(_ link: String) {
        guard let session else { return }
        let parts = link.split(separator: "/").map(String.init)
        guard parts.count >= 2, let change = Int(parts[1]) else { return }
        session.current = change
        switch (parts[0], parts.count > 2 ? parts[2] : "") {
        case ("take", "ours"): session.take(.ours, at: change)
        case ("take", "theirs"): session.take(.theirs, at: change)
        case ("take", "both"): session.update { $0.take(.ours, at: change); $0.take(.theirs, at: change) }
        case ("merge", _): if !session.mergeWords(at: change) { NSSound.beep() }
        case ("reopen", _): session.reopen(change)
        default: break
        }
    }

    // MARK: Merge window and merge tool

    /// "Resolve…": the merge tool when the settings choose one, otherwise the merge window.
    func resolve() {
        if resolvingTool != nil, let path { openMergeTool(for: path) } else { openWindow() }
    }

    func openWindow() {
        guard let session else { return }
        if let existing = windows[session.path] {
            existing.showWindow(nil)
            return
        }
        let controller = MergeWindowController(session: session, preferences: diffPreferences, parent: view.window)
        controller.onMarkResolved = { [weak self, weak session] in
            guard let self, let session else { return }
            markResolved(session)
        }
        let path = session.path
        controller.onClosed = { [weak self] in self?.windows[path] = nil }
        windows[path] = controller
        controller.showWindow(nil)
    }

    // MARK: Resolving

    /// Writes the result and stages it. A file resolved on disk in the meantime keeps its text and is shown instead.
    func markResolved(_ session: ConflictSession) {
        guard let result = session.resolution.text else { return }
        let encoding = session.resolution.document.encoding
        let path = session.path
        guard !isResolved(path) else {
            windows[path]?.close()
            return show(path: path)
        }
        run(.result(path: path, text: result, encoding: encoding), for: path)
    }

    func perform(_ action: ConflictFileAction) {
        guard let path else { return }
        switch action {
        case .take(let side): run(.take(side, [path]), for: path)
        case .delete: run(.delete([path]), for: path)
        }
    }

    private func run(_ resolution: ConflictResolutionUseCase.Resolution, for path: String) {
        Task { [weak self, resolver] in
            do {
                try await resolver.resolve(resolution)
            } catch {
                self?.prompter.report(error, title: LocalizedStringResource("failure.conflict.notResolved", defaultValue: "Conflict not resolved", bundle: .module))
            }
            guard let self else { return }
            if self.path == path { reload() } else { model.checkResolved(path) }
        }
    }

    /// The file has no conflict any more: its session ends, its merge window closes, and the tab moves on if the pane shows it.
    private func resolved(_ path: String) {
        sessions = sessions.filter { $0.value.path != path }
        windows[path]?.close()
        windows[path] = nil
        if self.path == path || conflict == nil { onResolved?(path) }
    }

    /// Waits for the merge tool. Resolved there, the view gives way; otherwise the conflict is read again, as the tool may have changed the file.
    func openMergeTool(for path: String) {
        let currentModel = model
        Task { [weak self] in
            guard let self, model === currentModel, !tools.isMerging(path) else { return }
            if self.path == path, resolvingTool != nil { header.resolve.isEnabled = false }
            do {
                try await tools.merge(path)
            } catch {
                prompter.report(error, title: LocalizedStringResource("failure.conflict.mergeToolFailed", defaultValue: "Merge tool failed", bundle: .module))
            }
            guard model === currentModel else { return }
            onFilesDidChange?()
            if self.path == path {
                header.resolve.isEnabled = true
                show(path: path)
            }
        }
    }

    // MARK: - Commands

    /// Only while the conflict view shows an open conflict. Both ways to resolve it stay at hand here, whichever one "Resolve…" opens.
    func commands(_ state: CommandRules.State) -> [Command] {
        guard let conflict, !isResolved(conflict.path) else { return [] }
        let keywords = Command.searchWords(LocalizedStringResource("conflict.command.keywords", defaultValue: "conflict, merge, resolve, mergetool", bundle: .module))
        var commands: [Command] = []
        if case .text = conflict.content {
            commands.append(Command(id: "conflict.window", title: LocalizedStringResource("conflict.command.window", defaultValue: "Resolve in merge window", bundle: .module, comment: "Command that opens the conflicted file in the app's merge window"), keywords: keywords, glyph: .symbol("rectangle.split.3x1"), action: .run { [weak self] in self?.openWindow() }))
        }
        if let mergeTool {
            let path = conflict.path
            let reason = tools.mergeToolBlocker(for: path, isBinary: conflict.content == .binary)
            let title = LocalizedStringResource("conflict.command.mergeTool", defaultValue: "Open in \(mergeTool)", bundle: .module, comment: "Command that opens the conflicted file in git's merge tool; the argument is git's name of the tool")
            commands.append(Command(id: "conflict.mergeTool", title: title, keywords: keywords, glyph: .symbol("arrow.up.forward.app"), disabledReason: reason, action: .run { [weak self] in self?.openMergeTool(for: path) }))
        }
        return commands
    }
}
