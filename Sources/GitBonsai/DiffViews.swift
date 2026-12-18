import GitBonsaiCore
import AppKit
import GitEngine

/// The bar above a file diff: the change kind and the file (both paths for a rename), its counts, the choice between diff and whole file, hunk navigation, the file-wide action and the close button (also Esc), which brings the graph back.
final class DiffHeaderView: BarView {
    var onClose: (() -> Void)?
    var onModeChange: ((DiffMode) -> Void)?
    var onOptionsChange: ((DiffOptions) -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onFileAction: (() -> Void)?
    var onImageModeChange: ((ImageDiffMode) -> Void)?
    /// One file among several stacked ones: the stack closes them all and scrolls through them, so close and hunk navigation are left out.
    var isEmbedded = false {
        didSet {
            close.isHidden = isEmbedded
            close.keyEquivalent = isEmbedded ? "" : "\u{1b}"
        }
    }

    private let indicator = NSTextField(labelWithString: "")
    private let title = NSTextField(labelWithString: "")
    private let badge = BadgeView()
    private let stat = NSTextField(labelWithString: "")
    let modes = NSSegmentedControl(labels: DiffMode.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    /// Takes the place of `modes` for a changed image.
    let imageModes = NSSegmentedControl(labels: [], trackingMode: .selectOne, target: nil, action: nil)
    private(set) var offeredImageModes: [ImageDiffMode] = []
    /// Options of how a diff is shown: invisible characters, word diff and which whitespace differences are left out.
    let optionsButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private var options = DiffOptions()
    private let previous = NSButton()
    let next = NSButton()
    private let fileAction = NSButton()
    let close = NSButton()

    init() {
        super.init(edge: .bottom)
        // One line at a constant height: the folder gives way from the front before the file name, like in the file lists; for a rename the old part goes before the new one.
        title.usesSingleLineMode = true
        title.maximumNumberOfLines = 1
        title.cell?.wraps = false
        title.lineBreakMode = .byTruncatingHead
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        indicator.font = Theme.monoStrong
        indicator.setContentCompressionResistancePriority(.required, for: .horizontal)
        for (button, symbol, action, tip) in [(previous, "chevron.up", #selector(goPrevious(_:)), String(localized: "diff.toolbar.previousHunk", defaultValue: "Previous Hunk", bundle: .module)), (next, "chevron.down", #selector(goNext(_:)), String(localized: "diff.toolbar.nextHunk", defaultValue: "Next Hunk", bundle: .module))] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.toolTip = tip
        }
        modes.target = self
        modes.action = #selector(changeMode(_:))
        modes.toolTip = String(localized: "diff.toolbar.modeToolTip", defaultValue: "Show only the changes or the whole file", bundle: .module)
        imageModes.target = self
        imageModes.action = #selector(changeImageMode(_:))
        imageModes.toolTip = String(localized: "diff.image.modeToolTip", defaultValue: "Compare the images side by side, with a swipe line or faded over each other", bundle: .module)
        imageModes.isHidden = true
        configureOptions()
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

        let leading = NSStackView(views: [indicator, title, badge, stat])
        leading.spacing = Theme.Space.m
        leading.setCustomSpacing(Theme.Space.s, after: indicator)
        // The image toggle sits right of every control its text mode shows or hides, so switching leaves it under the pointer.
        let trailing = NSStackView(views: [modes, optionsButton, previous, next, imageModes, fileAction, close])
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
            leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.m),
            leading.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.m),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            leading.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -Theme.Space.m),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private func configureOptions() {
        optionsButton.bezelStyle = .rounded
        optionsButton.imagePosition = .imageOnly
        optionsButton.toolTip = String(localized: "diff.toolbar.options", defaultValue: "Diff Options", bundle: .module, comment: "Tooltip of the menu with options of how a diff is shown")
        showOptionStates()
    }

    /// The pull-down's first item is its face; the options follow from their data, with the current states.
    private func showOptionStates() {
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
        let invisibles = option(String(localized: "diff.options.invisibles", defaultValue: "Show invisible characters", bundle: .module, comment: "Diff option: mark tabs, trailing spaces, line endings and characters without a glyph"), isOn: options.showsInvisibles, toolTip: nil) { $0.showsInvisibles.toggle() }
        let words = option(String(localized: "diff.options.wordDiff", defaultValue: "Word diff", bundle: .module, comment: "Diff option: mark changed words within a line instead of whole lines"), isOn: options.wordDiff, toolTip: "git diff --word-diff") { $0.wordDiff.toggle() }
        let ignoreAll = option(String(localized: "diff.options.ignoreWhitespace", defaultValue: "Ignore whitespace", bundle: .module, comment: "Diff option: leave out every whitespace difference, git diff -w"), isOn: options.whitespace.ignoring == .all, toolTip: "git diff -w --ignore-cr-at-eol") { $0.whitespace.ignoring = $0.whitespace.ignoring == .all ? .nothing : .all }
        let ignoreAmount = option(String(localized: "diff.options.ignoreWhitespaceAmount", defaultValue: "Ignore whitespace changes", bundle: .module, comment: "Diff option: leave out changes in the amount of whitespace but not whitespace where there was none, git diff -b"), isOn: options.whitespace.ignoring == .changes, toolTip: "git diff -b --ignore-cr-at-eol") { $0.whitespace.ignoring = $0.whitespace.ignoring == .changes ? .nothing : .changes }
        let blankLines = option(String(localized: "diff.options.ignoreBlankLines", defaultValue: "Ignore blank lines", bundle: .module, comment: "Diff option: leave out added or removed empty lines, git diff --ignore-blank-lines"), isOn: options.whitespace.ignoresBlankLines, toolTip: "git diff --ignore-blank-lines") { $0.whitespace.ignoresBlankLines.toggle() }
        return [[invisibles], [words], [ignoreAll, ignoreAmount, blankLines]]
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
        indicator.isHidden = change.letter.isEmpty
        indicator.toolTip = change.word
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingHead
        let muted: [NSAttributedString.Key: Any] = [.font: Theme.body, .foregroundColor: Theme.inkMuted, .paragraphStyle: paragraph]
        let path = change.oldPath.map { RenamedPath.text(old: $0, new: selection.path) } ?? selection.path
        let name = selection.name
        let text = NSMutableAttributedString(string: String(path.dropLast(name.count)), attributes: muted)
        text.append(NSAttributedString(string: name, attributes: [.font: Theme.bodyStrong, .foregroundColor: Theme.ink, .paragraphStyle: paragraph]))
        title.attributedStringValue = text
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
        modes.isHidden = diff.map { $0.isBinary || $0.hunks.isEmpty } ?? true
        modes.selectedSegment = DiffMode.allCases.firstIndex(of: mode) ?? 0
        // A file whose changes the options leave out keeps the menu, so they can be turned off again.
        optionsButton.isHidden = modes.isHidden && !(diff != nil && options.changesHunks)
        self.options = options
        showOptionStates()
        let hasHunks = (diff?.hunks.count ?? 0) > 1 && !isEmbedded
        previous.isHidden = !hasHunks
        next.isHidden = !hasHunks
        fileAction.isHidden = !(selection.isStageable || selection.isUnstageable) || diff == nil
        fileAction.title = selection.isUnstageable ? String(localized: "diff.toolbar.unstageFile", defaultValue: "Unstage file", bundle: .module) : String(localized: "diff.toolbar.stageFile", defaultValue: "Stage file", bundle: .module)
    }

    /// For a changed image the image modes replace "Diff | Whole file", except in the text mode; outside it there are no hunks to step through. Nil puts the diff modes back.
    func showImageModes(_ mode: ImageDiffMode?, offered: [ImageDiffMode]) {
        offeredImageModes = offered
        imageModes.isHidden = mode == nil || offered.count < 2
        guard let mode else { return }
        imageModes.segmentCount = offered.count
        for (index, offeredMode) in offered.enumerated() {
            imageModes.setLabel(offeredMode.title, forSegment: index)
            imageModes.setWidth(0, forSegment: index)
        }
        imageModes.selectedSegment = offered.firstIndex(of: mode) ?? 0
        // The text of an SVG keeps "Diff | Whole file" and the options beside the image toggle.
        guard mode != .text else { return }
        modes.isHidden = true
        optionsButton.isHidden = true
        previous.isHidden = true
        next.isHidden = true
    }

    @objc private func closeDiff(_ sender: Any?) { onClose?() }
    @objc private func changeMode(_ sender: Any?) {
        guard DiffMode.allCases.indices.contains(modes.selectedSegment) else { return }
        onModeChange?(DiffMode.allCases[modes.selectedSegment])
    }
    @objc private func changeImageMode(_ sender: Any?) {
        guard offeredImageModes.indices.contains(imageModes.selectedSegment) else { return }
        onImageModeChange?(offeredImageModes[imageModes.selectedSegment])
    }
    @objc private func goPrevious(_ sender: Any?) { onPrevious?() }
    @objc private func goNext(_ sender: Any?) { onNext?() }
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
