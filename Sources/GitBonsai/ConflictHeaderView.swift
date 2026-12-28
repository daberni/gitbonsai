import GitBonsaiCore
import AppKit
import GitEngine
import System

/// The bar above the conflict view: the file and the kind of conflict, the navigation between conflicts, the word merge of simple conflicts, the non-conflicting changes of either side, the choices for every open conflict, "Resolve…", "Mark resolved" and the close button (also Esc), which leads back to the graph.
/// In the history pane it counts the open conflicts, has the word merge and leads to the merge window or the chosen merge tool; one split button is the way forward: "Resolve…" while conflicts are open, "Mark resolved" once none is, with the other choices in its menu. For a file one side deleted, the button's menu offers only keeping or deleting it; for a file already resolved on disk, only marking it resolved or restoring its conflict markers. The merge window counts the changes and open conflicts, has the word merge, the non-conflicting changes and the choice for open conflicts, and closes like any window.
final class ConflictHeaderView: BarView {
    enum Mode { case pane, window }

    private let mode: Mode
    var onBack: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    /// The sides to take into every open conflict, in order.
    var onWholeFile: (([ConflictSide]) -> Void)?
    var onMergeWords: (() -> Void)?
    /// The sides whose non-conflicting changes go into the result.
    var onApplyNonConflicting: ((Set<ConflictSide>) -> Void)?
    /// "Resolve…": the merge window, or the merge tool chosen in the settings.
    var onResolve: (() -> Void)?
    var onOpenWindow: (() -> Void)?
    var onOpenMergeTool: (() -> Void)?
    /// Stages the file as it is on disk, conflict markers included.
    var onMarkResolvedIgnoringConflicts: (() -> Void)?
    var onFileAction: ((ConflictFileAction) -> Void)?
    var onRestoreMarkers: (() -> Void)?
    var onMarkResolved: (() -> Void)?

    private let indicator = NSTextField(labelWithString: "U")
    private let title = NSTextField(labelWithString: "")
    private let badge = BadgeView()
    private let previous = NSButton()
    private let next = NSButton()
    private let counter = NSTextField(labelWithString: "")
    private(set) lazy var resolve: NSComboButton = {
        let button = NSComboButton(title: resolveTitle, menu: resolveMenu, target: self, action: #selector(runPrimary(_:)))
        button.style = .split
        return button
    }()
    private let resolveMenu = NSMenu()
    private let resolveTitle = String(localized: "conflict.resolve.title", defaultValue: "Resolve…", bundle: .module, comment: "Button that opens the conflicted file in the merge window or in the merge tool chosen in the settings")
    /// A file one side deleted: the side that still has it, and what each side did.
    struct DeletedFile {
        let keptSide: ConflictSide
        let explanation: String
    }
    /// What the bar acts on.
    enum Content {
        /// Text to merge, with its number of changes.
        case text(changes: Int)
        /// Resolved on disk already.
        case resolved
        case deletedFile(DeletedFile)
        /// Only whole sides can be taken: no merge window, "Resolve…" shows only for a merge tool.
        case wholeSides
    }
    private var content = Content.text(changes: 0)
    private var isText: Bool { if case .text = content { true } else { false } }
    private var deletedFile: DeletedFile? { if case .deletedFile(let file) = content { file } else { nil } }
    private var isResolved: Bool { if case .resolved = content { true } else { false } }
    let mergeWords = NSButton()
    private let changes = NSTextField(labelWithString: "")
    /// "Apply non-conflicting:" with one segment per choice, so what it does reads without opening a menu.
    private let nonConflicting = NSStackView()
    private let nonConflictingLabel = NSTextField(labelWithString: String(localized: "conflict.nonConflicting.label", defaultValue: "Apply non-conflicting:", bundle: .module, comment: "Label before the segments that put the changes only one side made into the result"))
    private let nonConflictingChoice = NSSegmentedControl(labels: [
        String(localized: "conflict.nonConflicting.ours", defaultValue: "Ours", bundle: .module, comment: "Segment that applies the non-conflicting changes of our side"),
        String(localized: "conflict.nonConflicting.both", defaultValue: "Both", bundle: .module, comment: "Segment that applies the non-conflicting changes of both sides"),
        String(localized: "conflict.nonConflicting.theirs", defaultValue: "Theirs", bundle: .module, comment: "Segment that applies the non-conflicting changes of their side"),
    ], trackingMode: .momentary, target: nil, action: nil)
    private static let nonConflictingSides: [Set<ConflictSide>] = [[.ours], [.ours, .theirs], [.theirs]]
    private let wholeFile = NSPopUpButton(frame: .zero, pullsDown: true)
    let markResolved = PushButton(String(localized: "conflict.markResolved", defaultValue: "Mark resolved", bundle: .module, comment: "Button that writes the result of a conflicted file and stages it"), role: .primary)
    private let close = NSButton()
    private let leading = NSStackView()
    private let trailing = NSStackView()
    /// The elements `show` made visible that give way when the bar is too narrow; nothing is squeezed.
    private var optional: [NSView] { [badge, changes, counter] }
    private var wanted: Set<ObjectIdentifier> = []
    private var isFitting = false
    private var fittedSignature = ""

    init(mode: Mode) {
        self.mode = mode
        super.init(edge: .bottom)
        counter.font = Theme.captionDigits
        counter.lineBreakMode = .byTruncatingTail
        counter.allowsExpansionToolTips = true
        counter.setContentCompressionResistancePriority(.required, for: .horizontal)
        changes.font = Theme.captionDigits
        changes.textColor = Theme.inkMuted
        changes.setContentCompressionResistancePriority(.required, for: .horizontal)
        showResolveTool(nil, mergeTool: nil, mergeToolBlocker: nil)
        indicator.font = Theme.monoStrong
        indicator.textColor = Theme.persimmon
        indicator.setContentCompressionResistancePriority(.required, for: .horizontal)
        title.usesSingleLineMode = true
        title.cell?.wraps = false
        title.lineBreakMode = .byTruncatingHead
        // The file name truncates once the optional elements are gone; buttons never shrink.
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        let arrows = [
            (previous, "chevron.up", NSUpArrowFunctionKey, #selector(goPrevious(_:)), String(localized: "conflict.previousConflict", defaultValue: "Previous conflict (⌥⌘↑)", bundle: .module, comment: "Tooltip of the button that moves to the previous conflict of the merge")),
            (next, "chevron.down", NSDownArrowFunctionKey, #selector(goNext(_:)), String(localized: "conflict.nextConflict", defaultValue: "Next conflict (⌥⌘↓)", bundle: .module, comment: "Tooltip of the button that moves to the next conflict of the merge")),
        ]
        for (button, symbol, key, action, tip) in arrows {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.toolTip = tip
            button.keyEquivalent = String(Character(UnicodeScalar(UInt16(key))!))
            button.keyEquivalentModifierMask = [.command, .option]
        }
        configureWholeFile()
        mergeWords.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)
        mergeWords.imagePosition = .imageOnly
        mergeWords.setAccessibilityLabel(String(localized: "conflict.mergeWords", defaultValue: "Merge simple conflicts", bundle: .module, comment: "Button that merges conflicts word by word where both sides changed different words of the same lines"))
        mergeWords.bezelStyle = .rounded
        mergeWords.toolTip = mergeWordsToolTip
        mergeWords.target = self
        mergeWords.action = #selector(runMergeWords(_:))
        nonConflictingLabel.font = Theme.caption
        nonConflictingLabel.textColor = Theme.inkMuted
        nonConflictingChoice.target = self
        nonConflictingChoice.action = #selector(chooseNonConflicting(_:))
        nonConflictingChoice.setAccessibilityIdentifier("conflict.nonConflicting")
        nonConflicting.setViews([nonConflictingLabel, nonConflictingChoice], in: .leading)
        nonConflicting.spacing = Theme.Space.s
        nonConflicting.toolTip = String(localized: "conflict.nonConflicting.toolTip", defaultValue: "Put the changes only one side made back into the result", bundle: .module, comment: "Tooltip of the segments that take the non-conflicting changes of one or both sides")
        markResolved.target = self
        markResolved.action = #selector(runMarkResolved(_:))
        let closeSymbol = NSImage.SymbolConfiguration(pointSize: Theme.Icon.small, weight: .medium)
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "diff.toolbar.close", defaultValue: "Close", bundle: .module))?.withSymbolConfiguration(closeSymbol)
        close.bezelStyle = .rounded
        close.toolTip = String(localized: "diff.toolbar.closeToolTip", defaultValue: "Close (Esc)", bundle: .module)
        close.target = self
        close.action = #selector(goBack(_:))
        close.keyEquivalent = "\u{1b}"

        leading.setViews([indicator, title, badge], in: .leading)
        leading.spacing = Theme.Space.m
        leading.setCustomSpacing(Theme.Space.s, after: indicator)
        trailing.setViews([changes, counter, previous, next, mergeWords, nonConflicting, wholeFile, resolve, markResolved, close], in: .leading)
        trailing.spacing = Theme.Space.s
        trailing.setCustomSpacing(Theme.Space.m, after: next)
        trailing.setCustomSpacing(Theme.Space.m, after: markResolved)
        for stack in [leading, trailing] {
            // Hidden elements take no room, so the bar can tell what fits.
            stack.detachesHiddenViews = true
            stack.orientation = .horizontal
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
        }
        NSLayoutConstraint.activate([
            leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.m),
            leading.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.m),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            leading.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -Theme.Space.m),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private func configureWholeFile() {
        wholeFile.bezelStyle = .rounded
        let face = NSMenuItem(title: String(localized: "conflict.wholeFile", defaultValue: "Open conflicts", bundle: .module, comment: "Pull-down that resolves every open conflict of the file the same way"), action: nil, keyEquivalent: "")
        wholeFile.menu?.addItem(face)
        let choices: [(String, [ConflictSide])] = [
            (String(localized: "conflict.choice.ours", defaultValue: "Ours", bundle: .module, comment: "Resolve the open conflicts with our side"), [.ours]),
            (String(localized: "conflict.choice.theirs", defaultValue: "Theirs", bundle: .module, comment: "Resolve the open conflicts with their side"), [.theirs]),
            (String(localized: "conflict.choice.oursThenTheirs", defaultValue: "Ours, then Theirs", bundle: .module, comment: "Resolve the open conflicts with both sides, ours first"), [.ours, .theirs]),
            (String(localized: "conflict.choice.theirsThenOurs", defaultValue: "Theirs, then Ours", bundle: .module, comment: "Resolve the open conflicts with both sides, theirs first"), [.theirs, .ours]),
        ]
        for (title, order) in choices {
            let item = NSMenuItem(title: title, action: #selector(chooseWholeFile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = order
            wholeFile.menu?.addItem(item)
        }
    }

    /// The file, its kind and what there is to act on; for a file one side deleted, the badge's tooltip names what each side did.
    func show(path: String, kind: ConflictKind, content: Content) {
        self.content = content
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingHead
        let name = FilePath(path).name
        let text = NSMutableAttributedString(string: String(path.dropLast(name.count)), attributes: [.font: Theme.body, .foregroundColor: Theme.inkMuted, .paragraphStyle: paragraph])
        text.append(NSAttributedString(string: name, attributes: [.font: Theme.bodyStrong, .foregroundColor: Theme.ink, .paragraphStyle: paragraph]))
        title.attributedStringValue = text
        title.toolTip = path
        badge.text = ConflictSides.word(for: kind)
        badge.toolTip = deletedFile?.explanation
        // The deletion is the decision the file waits for.
        badge.tint = deletedFile == nil ? nil : Theme.persimmon
        indicator.textColor = isResolved ? Theme.moss : Theme.persimmon
        let inWindow = mode == .window
        previous.isHidden = if case .text(let changes) = content { changes < 2 } else { true }
        next.isHidden = previous.isHidden
        counter.isHidden = !isText && !isResolved
        changes.isHidden = !isText || !inWindow
        mergeWords.isHidden = !isText
        for control in [nonConflicting, wholeFile] as [NSView] { control.isHidden = !isText || !inWindow }
        close.isHidden = inWindow
        if isResolved { showProgress(open: 0, mergeable: nil) } else { showPrimary() }
        wanted = Set(optional.filter { !$0.isHidden }.map(ObjectIdentifier.init))
    }

    /// What the pane's split button does: "Resolve…" while conflicts are open, "Mark resolved" once all are decided, so one button carries the way forward; for a deleted file it only opens its menu.
    private enum Primary { case resolve, markResolved, menu }
    private var primary: Primary {
        if deletedFile != nil { return .menu }
        return isResolved || isText && openConflicts == 0 ? .markResolved : .resolve
    }
    private var resolveTip: String?
    private var openConflicts = 0
    /// The tool "Resolve…" opens instead of the merge window.
    private var resolvingTool: String?
    /// Git's configured merge tool and why it cannot open now, for the menu.
    private var mergeTool: String?
    private var mergeToolBlocker: String?

    /// The pane's way forward is the split button: "Resolve…" while conflicts are open, "Mark resolved" once none is; for a deleted file it only opens the menu with Keep File and Delete File. The merge window always shows "Mark resolved", enabled once none is open.
    private func showPrimary() {
        if mode == .window {
            resolve.isHidden = true
            markResolved.isHidden = !isText
            return
        }
        let primary = primary
        markResolved.isHidden = true
        resolve.isHidden = primary == .resolve && !isText && resolvingTool == nil
        // A deleted file has nothing to open: the whole button shows the menu, and the file is only kept or deleted.
        resolve.style = primary == .menu ? .unified : .split
        resolveMenu.items = MenuAdapter.items([resolveMenuEntries()])
        let title = primary == .markResolved ? markResolved.title : resolveTitle
        if resolve.title != title { resolve.title = title }
        resolve.setAccessibilityLabel(title)
        resolve.toolTip = primary == .resolve ? resolveTip : nil
        fittedSignature = ""
        needsLayout = true
    }
    private let mergeWordsToolTip = String(localized: "conflict.mergeWordsToolTip", defaultValue: "Merge simple conflicts: combines changes of both sides to different words of the same lines", bundle: .module, comment: "Tooltip of the wand button that merges conflicts word by word")

    /// What "Resolve…" opens (`resolvingTool`, else the merge window), also when the setting changes while the file is shown, and its menu: the three columns, git's merge tool and marking it resolved with its conflict markers.
    /// `mergeTool` is git's configured tool, offered in the menu whatever the settings choose; `mergeToolBlocker` says why it cannot open now.
    func showResolveTool(_ resolvingTool: String?, mergeTool: String?, mergeToolBlocker: String?) {
        self.resolvingTool = resolvingTool
        self.mergeTool = mergeTool
        self.mergeToolBlocker = mergeToolBlocker
        let tip: String
        if let resolvingTool {
            tip = String(localized: "conflict.resolve.mergeToolToolTip", defaultValue: "Open in \(resolvingTool)", bundle: .module, comment: "Tooltip of Resolve… when it opens the merge tool chosen in the settings; the argument is git's name of the tool")
        } else {
            tip = String(localized: "conflict.resolve.windowToolTip", defaultValue: "Resolve side by side in the merge window", bundle: .module, comment: "Tooltip of Resolve… when it opens the app's merge window")
        }
        resolveTip = tip
        showPrimary()
        fittedSignature = ""
        needsLayout = true
    }

    /// The split button's menu: keeping or deleting a deleted file, the three columns, git's merge tool, then the two ways to finish, the one that keeps conflict markers last.
    private func resolveMenuEntries() -> [MenuEntry] {
        var mark = MenuEntry(RefString(verbatim: markResolved.title)) { [weak self] in self?.onMarkResolved?() }
        if isResolved {
            // The three columns and the merge tool start over from the two sides and would replace the resolution.
            var markers = MenuEntry(LocalizedStringResource("conflict.menu.restoreMarkers", defaultValue: "Restore Conflict Markers", bundle: .module)) { [weak self] in self?.onRestoreMarkers?() }
            markers.toolTip = ConflictResolutionUseCase.Resolution.restoreMarkers([]).command
            return [mark, markers]
        }
        var entries: [MenuEntry] = []
        if let deletedFile {
            var keep = MenuEntry(LocalizedStringResource("conflict.menu.keepFile", defaultValue: "Keep File", bundle: .module, comment: "Resolves a conflict where one side deleted the file by keeping the other side's file.")) { [weak self] in self?.onFileAction?(.take(deletedFile.keptSide)) }
            keep.toolTip = ConflictResolutionUseCase.Resolution.take(deletedFile.keptSide, []).command
            var delete = MenuEntry(LocalizedStringResource("conflict.menu.deleteFile", defaultValue: "Delete File", bundle: .module, comment: "Resolves a conflict by deleting the file.")) { [weak self] in self?.onFileAction?(.delete) }
            delete.toolTip = ConflictResolutionUseCase.Resolution.delete([]).command
            entries += [keep, delete]
        }
        if isText {
            entries.append(MenuEntry(LocalizedStringResource("conflict.resolve.menu.columns", defaultValue: "Open in three Columns", bundle: .module, comment: "Menu item of Resolve…: opens the conflicted file in the app's merge window with ours, the result and theirs side by side")) { [weak self] in self?.onOpenWindow?() })
        }
        if let mergeTool {
            var tool = MenuEntry(LocalizedStringResource("conflict.menu.openMergeTool", defaultValue: "Open in \(mergeTool)", bundle: .module, comment: "Opens the conflicted file in git's merge tool; the argument is git's name of the tool")) { [weak self] in self?.onOpenMergeTool?() }
            tool.toolTip = "git mergetool --gui"
            tool.disabledReason = mergeToolBlocker
            entries.append(tool)
        }
        if isText {
            if primary != .markResolved {
                mark.disabledReason = String(localized: "conflict.markResolvedWaiting", defaultValue: "Decide every conflict first", bundle: .module, comment: "Tooltip of the disabled Mark resolved button")
            }
            var stage = MenuEntry(LocalizedStringResource("conflict.resolve.menu.markResolvedIgnoringConflicts", defaultValue: "Mark resolved, ignoring Conflicts", bundle: .module, comment: "Menu item of Resolve…: stages the conflicted file as it is on disk, conflict markers included, like git add")) { [weak self] in self?.onMarkResolvedIgnoringConflicts?() }
            stage.toolTip = String(localized: "conflict.resolve.menu.markResolvedIgnoringConflicts.toolTip", defaultValue: "Stages the file as it is (git add); its conflict markers stay in the file", bundle: .module, comment: "Tooltip of the menu item that marks a conflicted file resolved without resolving its conflicts")
            entries += [mark, stage]
        }
        return entries
    }

    /// The segments of non-conflicting changes name the two sides in their tooltips.
    func showSides(_ sides: ConflictSides) {
        for (segment, choice) in Self.nonConflictingSides.enumerated() {
            nonConflictingChoice.setToolTip(Self.nonConflictingToolTip(choice, sides: sides), forSegment: segment)
        }
    }

    private static func nonConflictingToolTip(_ choice: Set<ConflictSide>, sides: ConflictSides) -> String {
        guard choice.count == 1, let side = choice.first else {
            return String(localized: "conflict.nonConflicting.all", defaultValue: "Apply all non-conflicting changes", bundle: .module, comment: "Takes the changes only one side made, of both sides")
        }
        let name = side == .ours ? sides.ours : sides.theirs
        return RefString(LocalizedStringResource("conflict.nonConflicting.side", defaultValue: "Apply non-conflicting changes of \(name)", bundle: .module, comment: "Takes the changes only this side made; the argument is the branch")).plain
    }

    /// Mark resolved waits until no conflict is open; the word merge acts on the `mergeable` open conflicts (nil while git has not answered, which disables it without saying none is simple), the choice for open conflicts on all open ones.
    /// `changes` and `untaken` (per side, non-conflicting changes not in the result) are for the merge window.
    func showProgress(open: Int, mergeable: Int?, changes count: Int = 0, untaken: [ConflictSide: Int] = [:]) {
        changes.stringValue = String(localized: "conflict.changeCount", defaultValue: "\(count) changes", bundle: .module, comment: "Header of the merge window: how many places differ from the base")
        let all = untaken.values.reduce(0, +)
        for (segment, choice) in Self.nonConflictingSides.enumerated() {
            nonConflictingChoice.setEnabled(choice.contains { (untaken[$0] ?? 0) > 0 }, forSegment: segment)
        }
        nonConflictingLabel.textColor = all > 0 ? Theme.inkMuted : Theme.inkFaint
        counter.stringValue = open == 0
            ? String(localized: "conflict.counterResolved", defaultValue: "All conflicts resolved", bundle: .module, comment: "Caption of the result column: no conflict is open")
            : String(localized: "conflict.counter", defaultValue: "\(open) conflicts open", bundle: .module, comment: "Caption of the result column: how many conflicts still need a decision")
        counter.textColor = open == 0 ? Theme.moss : Theme.persimmon
        openConflicts = open
        showPrimary()
        markResolved.isEnabled = open == 0
        markResolved.toolTip = open == 0 ? nil : String(localized: "conflict.markResolvedWaiting", defaultValue: "Decide every conflict first", bundle: .module, comment: "Tooltip of the disabled Mark resolved button")
        mergeWords.isEnabled = (mergeable ?? 0) > 0
        mergeWords.toolTip = mergeable != 0 ? mergeWordsToolTip : String(localized: "conflict.mergeWordsNone", defaultValue: "No open conflict is simple: both sides changed the same words", bundle: .module, comment: "Tooltip of the disabled wand button: no open conflict can be merged word by word")
        wholeFile.isEnabled = open > 0
    }

    override func layout() {
        super.layout()
        fitToWidth()
    }

    /// Shows every wanted element that fits at its full size: first the badge goes, then "Resolve…" keeps only its icon, then the counter goes.
    /// The widths are measured first and only elements whose visibility changes are touched, so the layout this triggers settles at once.
    private func fitToWidth() {
        let signature = "\(bounds.width)|\(wanted.count)|\(counter.stringValue)|\(changes.stringValue)|\(title.stringValue)"
        guard !isFitting, bounds.width > 0, signature != fittedSignature else { return }
        isFitting = true
        defer { isFitting = false }
        fittedSignature = signature
        let small = Theme.Space.s
        let wide = Theme.Space.m
        func width(_ view: NSView) -> CGFloat { view.fittingSize.width }
        // The file name needs room for at least its last part.
        let fixedLeading = width(indicator) + small + min(width(title), Theme.Conflict.minimumTitle)
        let buttons: [NSView] = [previous, next, mergeWords, nonConflicting, wholeFile, markResolved, close]
        let alwaysTrailing = buttons.filter { !$0.isHidden }
        let resolveWidth = resolve.isHidden ? 0 : width(resolve)
        let available = bounds.width - 3 * wide
        func needed(_ visible: [NSView]) -> CGFloat {
            let trailingViews: [NSView] = alwaysTrailing + visible.filter { $0 !== badge }
            let badgeWidth: CGFloat = visible.contains(badge) ? wide + width(badge) : 0
            let viewsWidth: CGFloat = trailingViews.reduce(0) { $0 + width($1) }
            let gaps: CGFloat = CGFloat(trailingViews.count + 1) * small + 2 * wide
            return fixedLeading + badgeWidth + viewsWidth + gaps + resolveWidth
        }
        // The badge goes first, then the counter.
        var visible = optional.filter { wanted.contains(ObjectIdentifier($0)) }
        if needed(visible) > available { visible.removeAll { $0 === badge } }
        while !visible.isEmpty, needed(visible) > available { visible.removeFirst() }
        for view in optional {
            let hidden = !visible.contains(view)
            if view.isHidden != hidden { view.isHidden = hidden }
        }
    }

    @objc private func goBack(_ sender: Any?) { onBack?() }
    @objc private func goPrevious(_ sender: Any?) { onPrevious?() }
    @objc private func goNext(_ sender: Any?) { onNext?() }
    @objc private func runMarkResolved(_ sender: Any?) { onMarkResolved?() }
    @objc private func runMergeWords(_ sender: Any?) { onMergeWords?() }
    @objc private func runPrimary(_ sender: Any?) {
        switch primary {
        case .menu:
            // A unified combo button runs its action on a click; for a deleted file the click shows the choices instead.
            let below = resolve.isFlipped ? resolve.bounds.maxY + Theme.Space.xs : -Theme.Space.xs
            resolveMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: below), in: resolve)
        case .markResolved where mode == .pane: onMarkResolved?()
        case .markResolved, .resolve: onResolve?()
        }
    }
    @objc private func chooseNonConflicting(_ sender: NSSegmentedControl) {
        onApplyNonConflicting?(Self.nonConflictingSides[sender.selectedSegment])
    }
    @objc private func chooseWholeFile(_ sender: NSMenuItem) {
        guard let order = sender.representedObject as? [ConflictSide] else { return }
        onWholeFile?(order)
    }
}
