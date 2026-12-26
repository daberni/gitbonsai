import GitBonsaiCore
import AppKit
import GitEngine

/// The bar above a file diff: the change kind and the file (both paths for a rename), its counts, the choice between diff and whole file, hunk navigation, the file-wide action and the close button (also Esc), which brings the graph back.
final class DiffHeaderView: BarView {
    var onClose: (() -> Void)?
    var onModeChange: ((DiffMode) -> Void)?
    var onOptionsChange: ((DiffOptions) -> Void)?
    var onWrapsLinesChange: ((Bool) -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onFileAction: (() -> Void)?
    var onImageModeChange: ((ImageDiffMode) -> Void)?
    /// One file among several stacked ones: the stack closes them all and scrolls through them, so close, hunk navigation and wrapping, which holds for every file, are left out.
    var isEmbedded = false {
        didSet {
            want(close, !isEmbedded)
            close.keyEquivalent = isEmbedded ? "" : "\u{1b}"
            toggles.offer(isEmbedded ? [.invisibles] : [.invisibles, .wrapping])
        }
    }
    var wrapsLines = false { didSet { toggles.set(.wrapping, on: wrapsLines) } }

    private let indicator = NSTextField(labelWithString: "")
    let title = FilePathField()
    private let badge = BadgeView()
    private let stat = NSTextField(labelWithString: "")
    let modes = ModePicker(toolTip: String(localized: "diff.toolbar.modeToolTip", defaultValue: "Show only the changes or the whole file", bundle: .module))
    /// Takes the place of `modes` for a changed image.
    let imageModes = ModePicker(toolTip: String(localized: "diff.image.modeToolTip", defaultValue: "Compare the images side by side, with a swipe line or faded over each other", bundle: .module))
    private(set) var offeredImageModes: [ImageDiffMode] = []
    let toggles = DiffToggles([.invisibles, .wrapping])
    /// Options that change what the diff contains: word diff and which whitespace differences are left out.
    let optionsButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private var options = DiffOptions()
    /// Previous and next hunk.
    let hunkSteps: NSSegmentedControl = {
        let steps = NSSegmentedControl()
        steps.segmentCount = 2
        steps.trackingMode = .momentary
        return steps
    }()
    private let fileAction = NSButton()
    let close = NSButton()
    private let leading: NSStackView
    private let trailing: NSStackView
    private let minimumTitle: NSLayoutConstraint
    /// Controls the shown file or mode has no use for. A wanted one can still be hidden for lack of room.
    private var unwanted: Set<NSView> = []

    init() {
        leading = NSStackView(views: [indicator, title, badge, stat])
        // The image toggle sits right of every control its text mode shows or hides, so switching leaves it under the pointer.
        trailing = NSStackView(views: [modes, toggles, optionsButton, hunkSteps, imageModes, fileAction, close])
        minimumTitle = title.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
        super.init(edge: .bottom)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        indicator.font = Theme.monoStrong
        indicator.setContentCompressionResistancePriority(.required, for: .horizontal)
        for (index, symbol, tip) in [(0, "chevron.up", String(localized: "diff.toolbar.previousHunk", defaultValue: "Previous Hunk", bundle: .module)), (1, "chevron.down", String(localized: "diff.toolbar.nextHunk", defaultValue: "Next Hunk", bundle: .module))] {
            hunkSteps.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: tip), forSegment: index)
            hunkSteps.setToolTip(tip, forSegment: index)
        }
        hunkSteps.target = self
        hunkSteps.action = #selector(stepHunk(_:))
        modes.onChange = { [weak self] in self?.onModeChange?(DiffMode.allCases[$0]) }
        imageModes.onChange = { [weak self] index in
            guard let self else { return }
            onImageModeChange?(offeredImageModes[index])
        }
        want(imageModes, false)
        configureOptions()
        toggles.onChange = { [weak self] toggle, isOn in
            switch toggle {
            case .invisibles: self?.change { $0.showsInvisibles = isOn }
            case .wrapping: self?.onWrapsLinesChange?(isOn)
            }
        }
        let closeSymbol = NSImage.SymbolConfiguration(pointSize: Theme.Icon.small, weight: .medium)
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "diff.toolbar.close", defaultValue: "Close", bundle: .module))?.withSymbolConfiguration(closeSymbol)
        close.bezelStyle = .rounded
        close.toolTip = String(localized: "diff.toolbar.closeToolTip", defaultValue: "Close (Esc)", bundle: .module)
        close.target = self
        close.action = #selector(closeDiff(_:))
        close.keyEquivalent = "\u{1b}"
        fileAction.bezelStyle = .rounded
        fileAction.target = self
        fileAction.action = #selector(runFileAction(_:))

        leading.spacing = Theme.Space.m
        leading.setCustomSpacing(Theme.Space.s, after: indicator)
        trailing.spacing = Theme.Space.s
        trailing.setCustomSpacing(Theme.Space.m, after: optionsButton)
        trailing.setCustomSpacing(Theme.Space.m, after: imageModes)
        trailing.setCustomSpacing(Theme.Space.m, after: fileAction)
        for stack in [leading, trailing] {
            stack.orientation = .horizontal
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
        }
        NSLayoutConstraint.activate([
            minimumTitle,
            leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.m),
            leading.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.m),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            leading.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -Theme.Space.m),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        fitToWidth()
        super.layout()
    }

    /// Keeps the file name readable: first the mode choices turn into drop-downs, the wide image modes before the diff modes, then the name is shortened, and where that is still too wide whole elements drop out. The name, the image modes and Close always stay.
    /// The room is measured with everything expanded, whatever shows now, so a width always gives the same result and the layout this triggers settles at once.
    private func fitToWidth() {
        guard bounds.width > 0 else { return }
        let titleWidth = min(title.nameWidth, Theme.Diff.roomyName)
        var missing = expandedWidth(of: leading, titleWidth: titleWidth) + expandedWidth(of: trailing, titleWidth: titleWidth) + 3 * Theme.Space.m - bounds.width
        for picker in [imageModes, modes] where isWanted(picker) {
            picker.isCollapsed = missing > 0
            if picker.isCollapsed { missing -= picker.expandedWidth - picker.collapsedWidth }
        }
        missing -= titleWidth - minimumTitle.constant
        for (group, stack) in [([stat], leading), ([badge], leading), ([optionsButton], trailing), ([toggles], trailing), ([hunkSteps], trailing), ([fileAction], trailing), ([modes], trailing)] as [([NSView], NSStackView)] {
            let isHidden = missing > 0
            for view in group where isWanted(view) {
                if isHidden { missing -= ((view as? ModePicker)?.collapsedWidth ?? view.fittingSize.width) + gap(after: view, in: stack) }
                if view.isHidden != isHidden { view.isHidden = isHidden }
            }
        }
    }

    private func isWanted(_ view: NSView) -> Bool {
        view === badge ? badge.text != nil : !unwanted.contains(view)
    }

    private func want(_ view: NSView, _ wanted: Bool) {
        if wanted { unwanted.remove(view) } else { unwanted.insert(view) }
        view.isHidden = !wanted
        needsLayout = true
    }

    private func expandedWidth(of stack: NSStackView, titleWidth: CGFloat) -> CGFloat {
        let shown = stack.arrangedSubviews.filter { isWanted($0) }
        let views = shown.reduce(0) { sum, view in
            switch view {
            case title: sum + titleWidth
            case let picker as ModePicker: sum + picker.expandedWidth
            default: sum + view.fittingSize.width
            }
        }
        return views + shown.dropLast().reduce(0) { $0 + gap(after: $1, in: stack) }
    }

    private func gap(after view: NSView, in stack: NSStackView) -> CGFloat {
        let custom = stack.customSpacing(after: view)
        return custom == NSStackView.useDefaultSpacing ? stack.spacing : custom
    }

    private func configureOptions() {
        optionsButton.bezelStyle = .rounded
        optionsButton.imagePosition = .imageOnly
        optionsButton.toolTip = String(localized: "diff.toolbar.options", defaultValue: "Diff Options", bundle: .module, comment: "Tooltip of the menu with options of how a diff is shown")
        showOptionStates()
    }

    /// The pull-down's first item is its face; the options follow from their data, with the current states.
    private func showOptionStates() {
        toggles.set(.invisibles, on: options.showsInvisibles)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let face = NSMenuItem()
        face.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: optionsButton.toolTip)
        menu.addItem(face)
        MenuAdapter.items(optionEntries()).forEach(menu.addItem)
        optionsButton.menu = menu
    }

    private func optionEntries() -> [[MenuEntry]] {
        func option(_ title: String, isOn: Bool, toolTip: String?, _ edit: @escaping (inout DiffOptions) -> Void) -> MenuEntry {
            var entry = MenuEntry(RefString(verbatim: title)) { [weak self] in self?.change(edit) }
            entry.isChecked = isOn
            entry.toolTip = toolTip
            return entry
        }
        let words = option(String(localized: "diff.options.wordDiff", defaultValue: "Word diff", bundle: .module, comment: "Diff option: mark changed words within a line instead of whole lines"), isOn: options.wordDiff, toolTip: "git diff --word-diff") { $0.wordDiff.toggle() }
        let ignoreAll = option(String(localized: "diff.options.ignoreWhitespace", defaultValue: "Ignore whitespace", bundle: .module, comment: "Diff option: leave out every whitespace difference, git diff -w"), isOn: options.whitespace.ignoring == .all, toolTip: "git diff -w --ignore-cr-at-eol") { $0.whitespace.ignoring = $0.whitespace.ignoring == .all ? .nothing : .all }
        let ignoreAmount = option(String(localized: "diff.options.ignoreWhitespaceAmount", defaultValue: "Ignore whitespace changes", bundle: .module, comment: "Diff option: leave out changes in the amount of whitespace but not whitespace where there was none, git diff -b"), isOn: options.whitespace.ignoring == .changes, toolTip: "git diff -b --ignore-cr-at-eol") { $0.whitespace.ignoring = $0.whitespace.ignoring == .changes ? .nothing : .changes }
        let blankLines = option(String(localized: "diff.options.ignoreBlankLines", defaultValue: "Ignore blank lines", bundle: .module, comment: "Diff option: leave out added or removed empty lines, git diff --ignore-blank-lines"), isOn: options.whitespace.ignoresBlankLines, toolTip: "git diff --ignore-blank-lines") { $0.whitespace.ignoresBlankLines.toggle() }
        return [[words], [ignoreAll, ignoreAmount, blankLines]]
    }

    private func change(_ edit: (inout DiffOptions) -> Void) {
        edit(&options)
        showOptionStates()
        onOptionsChange?(options)
    }

    func show(_ selection: FileSelection, diff: FileDiff?, mode: DiffMode, options: DiffOptions) {
        let change = DiffChange(selection: selection, diff: diff)
        indicator.stringValue = change.letter
        indicator.textColor = change.color
        want(indicator, !change.letter.isEmpty)
        indicator.toolTip = change.word
        title.show(path: change.oldPath.map { RenamedPath.text(old: $0, new: selection.path) } ?? selection.path, name: selection.name)
        minimumTitle.constant = min(title.nameWidth, Theme.Diff.minimumName)
        title.toolTip = change.description
        switch selection.source {
        case .commit: badge.text = nil
        case .revisions(let base, let target): badge.text = "\(base.short) → \(target.short)"
        case .unstaged: badge.text = String(localized: "files.state.unstaged", defaultValue: "unstaged", bundle: .module, comment: "Badge on a diff of unstaged changes")
        case .staged: badge.text = String(localized: "files.state.staged", defaultValue: "staged", bundle: .module, comment: "Badge on a diff of staged changes")
        case .untracked, .added: badge.text = String(localized: "files.state.untracked", defaultValue: "untracked", bundle: .module, comment: "Note on a file row: a file git does not track yet")
        case .workingTree(let base): badge.text = String(localized: "diff.badge.toWorkingDirectory", defaultValue: "\(base.short) → Working Directory", bundle: .module, comment: "Badge on a diff of a commit against the working directory; the argument is the commit's short SHA.")
        }
        stat.attributedStringValue = diff.map { FileRowView.statText($0.stat) } ?? NSAttributedString()
        // Binary files and files without changes have nothing to show in full.
        let hasLines = diff.map { !$0.isBinary && !$0.hunks.isEmpty } ?? false
        want(modes, hasLines)
        modes.show(DiffMode.allCases.map(\.title), selected: DiffMode.allCases.firstIndex(of: mode) ?? 0)
        // A file whose changes the options leave out keeps the menu, so they can be turned off again.
        want(optionsButton, hasLines || diff != nil && options.changesHunks)
        want(toggles, hasLines)
        self.options = options
        showOptionStates()
        let hasHunks = (diff?.hunks.count ?? 0) > 1 && !isEmbedded
        want(hunkSteps, hasHunks)
        want(fileAction, (selection.isStageable || selection.isUnstageable) && diff != nil)
        fileAction.title = selection.isUnstageable ? String(localized: "diff.toolbar.unstageFile", defaultValue: "Unstage file", bundle: .module) : String(localized: "diff.toolbar.stageFile", defaultValue: "Stage file", bundle: .module)
    }

    /// For a changed image the image modes replace "Diff | Whole file", except in the text mode; outside it there are no hunks to step through. Nil puts the diff modes back.
    func showImageModes(_ mode: ImageDiffMode?, offered: [ImageDiffMode]) {
        offeredImageModes = offered
        want(imageModes, mode != nil && offered.count >= 2)
        guard let mode else { return }
        imageModes.show(offered.map(\.title), selected: offered.firstIndex(of: mode) ?? 0)
        // The text of an SVG keeps "Diff | Whole file" and the options beside the image toggle.
        guard mode != .text else { return }
        for control in [modes, toggles, optionsButton, hunkSteps] as [NSView] { want(control, false) }
    }

    @objc private func closeDiff(_ sender: Any?) { onClose?() }
    @objc private func stepHunk(_ sender: Any?) { if hunkSteps.selectedSegment == 0 { onPrevious?() } else { onNext?() } }
    @objc private func runFileAction(_ sender: Any?) { onFileAction?() }
}

/// A small capsule with a word in it, for "unstaged" and the like.
final class BadgeView: NSView {
    var text: String? { didSet { isHidden = text == nil; invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// Colours the word and the outline, such as a file one side deleted; nil draws it muted.
    var tint: NSColor? { didSet { needsDisplay = true } }
    private var attributed: NSAttributedString { NSAttributedString(string: text ?? "", attributes: [.font: Theme.caption, .foregroundColor: tint ?? Theme.inkMuted]) }

    override var intrinsicContentSize: NSSize {
        NSSize(width: attributed.size().width + 2 * Theme.Diff.badgePadding, height: Theme.Diff.badgeHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: Theme.Stroke.hairline / 2, dy: Theme.Stroke.hairline / 2), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        Theme.surface2.setFill()
        path.fill()
        (tint ?? Theme.hairline).setStroke()
        path.stroke()
        let size = attributed.size()
        attributed.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

/// The header of one hunk: its range and section, and the actions for this hunk alone, or for its selected lines while it has some.
final class DiffHunkView: NSView {
    var onAction: (() -> Void)?
    var onDiscard: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    let action = NSButton()
    let discard = NSButton()
    private var blockedReason: String?
    /// The hunk the diff's single-key commands act on.
    var isCurrent = false { didSet { if isCurrent != oldValue { needsDisplay = true } } }
    private var labelLeading: NSLayoutConstraint!
    /// Room glass panels cover at the sides; the header's ground runs underneath, its label and buttons keep beside them.
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            labelLeading.constant = DiffNoticeView.textX + sideInsets.leading
            needsLayout = true
        }
    }
    /// Every title each button can take, so it keeps its width when the selection switches it between hunk and lines.
    private var actionTitles: [String] = []
    private var discardTitles: [String] = []

    /// A button's title and all titles it switches between.
    struct ButtonTitle {
        let shown: String
        let reserving: [String]
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = Theme.mono
        label.textColor = Theme.inkMuted
        label.lineBreakMode = .byTruncatingTail
        action.bezelStyle = .rounded
        action.controlSize = .small
        action.target = self
        action.action = #selector(run(_:))
        discard.bezelStyle = .rounded
        discard.controlSize = .small
        discard.target = self
        discard.action = #selector(runDiscard(_:))
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        labelLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DiffNoticeView.textX)
        addSubview(discard)
        addSubview(action)
        NSLayoutConstraint.activate([
            labelLeading,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: Theme.Diff.hunkLabelWidth),
        ])
    }

    /// The buttons keep to the right edge of the header, which spans the visible width; discarding sits left of staging.
    override func layout() {
        super.layout()
        fit(action, to: actionTitles)
        fit(discard, to: discardTitles)
        let end = bounds.maxX - sideInsets.trailing
        action.setFrameOrigin(NSPoint(x: end - Theme.Space.m - action.frame.width, y: (bounds.height - action.frame.height) / 2))
        let discardEnd = action.isHidden ? end - Theme.Space.m : action.frame.minX - Theme.Space.s
        discard.setFrameOrigin(NSPoint(x: discardEnd - discard.frame.width, y: (bounds.height - discard.frame.height) / 2))
        removeAllToolTips()
        if let blockedReason {
            let shown = [action, discard].filter { !$0.isHidden }.map(\.frame)
            if let first = shown.first { addToolTip(shown.dropFirst().reduce(first) { $0.union($1) }, owner: blockedReason as NSString, userData: nil) }
        }
    }

    /// As wide as the widest of `titles`.
    private func fit(_ button: NSButton, to titles: [String]) {
        let shown = button.title
        let width = titles.map { title in
            button.title = title
            return button.fittingSize.width
        }.max() ?? 0
        button.title = shown
        button.sizeToFit()
        button.setFrameSize(NSSize(width: max(width, button.frame.width), height: button.frame.height))
    }

    required init?(coder: NSCoder) { nil }

    /// With `blockedReason` the buttons stay in place but disabled, and hovering them shows the reason. A nil title hides its button.
    func show(_ hunk: DiffHunk, action actionTitle: ButtonTitle?, discard discardTitle: ButtonTitle?, blockedReason: String? = nil) {
        label.stringValue = hunk.header
        action.title = actionTitle?.shown ?? ""
        action.isHidden = actionTitle == nil
        actionTitles = actionTitle?.reserving ?? []
        discard.title = discardTitle?.shown ?? ""
        discard.isHidden = discardTitle == nil
        discardTitles = discardTitle?.reserving ?? []
        self.blockedReason = blockedReason
        for button in [action, discard] {
            button.isEnabled = blockedReason == nil
            // The hover tooltip belongs to the header, which shows it over disabled buttons too; accessibility reads the reason from the button.
            button.setAccessibilityHelp(blockedReason)
        }
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.surface1.setFill()
        bounds.fill()
        if isCurrent {
            Theme.surfaceSelected.setFill()
            bounds.fill()
            Theme.moss.setFill()
            NSRect(x: 0, y: 0, width: Theme.Diff.currentHunkBar, height: bounds.height).fill()
        }
        Theme.hairline.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: Theme.Stroke.hairline).fill()
        NSRect(x: 0, y: bounds.height - Theme.Stroke.hairline, width: bounds.width, height: Theme.Stroke.hairline).fill()
    }

    @objc private func run(_ sender: Any?) { onAction?() }
    @objc private func runDiscard(_ sender: Any?) { onDiscard?() }
}
