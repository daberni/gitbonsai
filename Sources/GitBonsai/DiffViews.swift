import GitBonsaiCore
import AppKit
import GitEngine

/// The bar above a file diff: the change kind and the file (both paths for a rename), its counts, the choice between diff and whole file, hunk navigation, the file-wide action and the close button (also Esc), which brings the graph back.
final class DiffHeaderView: BarView {
    var onClose: (() -> Void)?
    var onModeChange: ((DiffMode) -> Void)?
    var onFileAction: (() -> Void)?
    var onImageModeChange: ((ImageDiffMode) -> Void)?
    var onBlame: (() -> Void)?
    var onEdit: (() -> Void)?
    var onSave: (() -> Void)?
    /// Ends editing (also Esc).
    var onDone: (() -> Void)?
    /// Off where something else closes the diff: the bar over several files or the history window.
    var offersClose = true {
        didSet {
            close.keyEquivalent = offersClose ? "\u{1b}" : ""
            want(close, offersClose)
        }
    }
    /// Room the overview strip takes at the trailing edge.
    var trailingInset: CGFloat = 0 {
        didSet {
            trailingEdge.constant = -Theme.Space.m - trailingInset
            needsLayout = true
        }
    }

    private let indicator = NSTextField(labelWithString: "")
    let title = FilePathField()
    private let badge = BadgeView()
    private let stat = NSTextField(labelWithString: "")
    let modes = ModePicker(toolTip: String(localized: "diff.toolbar.modeToolTip", defaultValue: "Show only the changes or the whole file", bundle: .module))
    /// Takes the place of `modes` for a changed image.
    let imageModes = ModePicker(toolTip: String(localized: "diff.image.modeToolTip", defaultValue: "Compare the images side by side, with a swipe line or faded over each other", bundle: .module))
    private(set) var offeredImageModes: [ImageDiffMode] = []
    let toggles = DiffToggles()
    let hunkSteps = HunkSteps()
    let edit = NSButton()
    private let fileAction = NSButton()
    let save = NSButton()
    let done = NSButton()
    let close = NSButton()
    private let leading: NSStackView
    private let trailing: NSStackView
    private let minimumTitle: NSLayoutConstraint
    private lazy var trailingEdge = trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.m)
    /// Controls the shown file or mode has no use for. A wanted one can still be hidden for lack of room.
    private var unwanted: Set<NSView> = []

    init() {
        leading = NSStackView(views: [indicator, title, badge, stat])
        // The image toggle sits right of every control its text mode shows or hides, so switching leaves it under the pointer.
        trailing = NSStackView(views: [modes, toggles, hunkSteps, imageModes, edit, fileAction, save, done, close])
        minimumTitle = title.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
        super.init(edge: .bottom)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        indicator.font = Theme.monoStrong
        indicator.setContentCompressionResistancePriority(.required, for: .horizontal)
        modes.onChange = { [weak self] in if DiffMode.allCases.indices.contains($0) { self?.onModeChange?(DiffMode.allCases[$0]) } else { self?.onBlame?() } }
        imageModes.onChange = { [weak self] index in
            guard let self else { return }
            onImageModeChange?(offeredImageModes[index])
        }
        want(imageModes, false)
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
        edit.image = NSImage.pencil.sized(Theme.Icon.regular)
        edit.bezelStyle = .rounded
        edit.toolTip = String(localized: "diff.toolbar.editToolTip", defaultValue: "Edit the file (E)", bundle: .module)
        edit.setAccessibilityLabel(CommandSpec.editFile.title.text)
        edit.setAccessibilityIdentifier("diff.edit")
        edit.target = self
        edit.action = #selector(startEditing(_:))
        save.title = String(localized: "common.save", defaultValue: "Save", bundle: .module)
        save.bezelStyle = .rounded
        save.toolTip = String(localized: "files.editor.save.toolTip", defaultValue: "Save the file (⌘S)", bundle: .module)
        save.setAccessibilityIdentifier("editor.save")
        save.target = self
        save.action = #selector(saveFile(_:))
        done.title = String(localized: "files.editor.done.title", defaultValue: "Done", bundle: .module, comment: "Ends editing a file; the diff shows again")
        done.bezelStyle = .rounded
        done.toolTip = String(localized: "files.editor.done.toolTip", defaultValue: "Back to the diff (Esc)", bundle: .module)
        done.setAccessibilityIdentifier("editor.done")
        done.target = self
        done.action = #selector(endEditing(_:))
        for button in [edit, save, done] { want(button, false) }

        leading.spacing = Theme.Space.m
        leading.setCustomSpacing(Theme.Space.s, after: indicator)
        trailing.spacing = Theme.Space.s
        trailing.setCustomSpacing(Theme.Space.m, after: toggles)
        trailing.setCustomSpacing(Theme.Space.m, after: imageModes)
        trailing.setCustomSpacing(Theme.Space.m, after: fileAction)
        for stack in [leading, trailing] {
            stack.orientation = .horizontal
        }

        addConstrainedSubviews([leading, trailing])
        NSLayoutConstraint.activate([
            minimumTitle,
            leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.m),
            leading.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailingEdge,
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
        var missing = expandedWidth(of: leading, titleWidth: titleWidth) + expandedWidth(of: trailing, titleWidth: titleWidth) + 3 * Theme.Space.m + trailingInset - bounds.width
        for picker in [imageModes, modes] where isWanted(picker) {
            picker.isCollapsed = missing > 0
            if picker.isCollapsed { missing -= picker.expandedWidth - picker.collapsedWidth }
        }
        missing -= titleWidth - minimumTitle.constant
        for (group, stack) in [([stat], leading), ([badge], leading), ([edit], trailing), ([toggles], trailing), ([hunkSteps], trailing), ([fileAction], trailing), ([modes], trailing)] as [([NSView], NSStackView)] {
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

    /// The only file shown also has the controls that stand in the bar over several; the history window offers blame as a third mode.
    func show(_ selection: FileSelection, diff: FileDiff?, mode: DiffMode, options: DiffOptions, wrapsLines: Bool, isAlone: Bool, offersBlame: Bool = false, blames: Bool = false, offersEditing: Bool = false) {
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
        stat.attributedStringValue = blames ? NSAttributedString() : diff.map { FileRowView.statText($0.stat) } ?? NSAttributedString()
        // Binary files and files without changes have nothing to show in full.
        let hasLines = diff.map { !$0.isBinary && !$0.hunks.isEmpty } ?? false
        // A renamed file without other changes has no hunks but lines to blame.
        let canBlame = offersBlame && diff?.hasText == true
        want(modes, hasLines || canBlame)
        let blameTitle = canBlame ? [String(localized: "command.blame.title", defaultValue: "Blame", bundle: .module)] : []
        modes.show(DiffMode.allCases.map(\.title) + blameTitle, selected: blames && canBlame ? DiffMode.allCases.count : DiffMode.allCases.firstIndex(of: mode) ?? 0)
        // A file whose changes are all left out keeps the toggles, so they can be shown again.
        want(toggles, isAlone && (hasLines || blames || diff != nil && options.ignoresWhitespace))
        toggles.show(options, wrapsLines: wrapsLines)
        want(hunkSteps, isAlone && (diff?.hunks.count ?? 0) > 1)
        // Blame shows nothing of the changes. What acts on them stays in place, so the modes do not move under the pointer.
        hunkSteps.isEnabled = !blames
        toggles.setEnabled(!blames, for: .invisibles)
        toggles.setEnabled(!blames, for: .whitespace)
        want(edit, offersEditing)
        want(fileAction, (selection.isStageable || selection.isUnstageable) && diff != nil)
        fileAction.title = selection.isUnstageable ? String(localized: "diff.toolbar.unstageFile", defaultValue: "Unstage file", bundle: .module) : String(localized: "diff.toolbar.stageFile", defaultValue: "Stage file", bundle: .module)
    }

    /// The file is typed into: no modes and nothing that acts on its changes, but the ways to save and to get back to them.
    func showEditing(_ selection: FileSelection, diff: FileDiff?, hasUnsavedEdits: Bool, wrapsLines: Bool) {
        show(selection, diff: diff, mode: .file, options: DiffOptions(), wrapsLines: wrapsLines, isAlone: true)
        offersClose = false
        for control in [modes, hunkSteps, fileAction] as [NSView] { want(control, false) }
        for button in [toggles, save, done] as [NSView] { want(button, true) }
        toggles.setEnabled(false, for: .invisibles)
        toggles.setEnabled(false, for: .whitespace)
        stat.attributedStringValue = NSAttributedString()
        if diff == nil { badge.text = nil }
        if hasUnsavedEdits { badge.text = String(localized: "files.editor.badge.unsaved", defaultValue: "not saved", bundle: .module, comment: "Badge beside the name of a file being edited, while it has edits that are not on disk") }
        save.isEnabled = hasUnsavedEdits
        done.keyEquivalent = "\u{1b}"
    }

    /// For a changed image the image modes replace "Diff | Whole file", except in the text mode; outside it there are no hunks to step through. Nil puts the diff modes back.
    func showImageModes(_ mode: ImageDiffMode?, offered: [ImageDiffMode]) {
        offeredImageModes = offered
        want(imageModes, mode != nil && offered.count >= 2)
        guard let mode else { return }
        imageModes.show(offered.map(\.title), selected: offered.firstIndex(of: mode) ?? 0)
        // The text of an SVG keeps "Diff | Whole file" and the toggles beside the image toggle.
        guard mode != .text else { return }
        for control in [modes, toggles, hunkSteps] as [NSView] { want(control, false) }
    }

    @objc private func closeDiff(_ sender: Any?) { onClose?() }
    @objc private func startEditing(_ sender: Any?) { onEdit?() }
    @objc private func saveFile(_ sender: Any?) { onSave?() }
    @objc private func endEditing(_ sender: Any?) { onDone?() }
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

/// The header of one hunk: the function or type git found it in, and the actions for this hunk alone, or for its selected lines while it has some.
final class DiffHunkView: NSView {
    var onAction: (() -> Void)?
    var onDiscard: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    let action = NSButton()
    let discard = NSButton()
    private var blockedReason: String?
    /// The hunk the diff's single-key commands act on.
    var isCurrent = false { didSet { if isCurrent != oldValue { needsDisplay = true } } }
    /// Room glass panels cover at the sides; the header's ground runs underneath, its label and buttons keep beside them.
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) { didSet { needsLayout = true } }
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

        for view in [label, discard, action] { addSubview(view) }
    }

    /// The buttons keep to the right edge of the header, which spans the visible width; discarding sits left of staging, and the label ends before them.
    override func layout() {
        super.layout()
        fit(action, to: actionTitles)
        fit(discard, to: discardTitles)
        let end = bounds.maxX - sideInsets.trailing
        action.setFrameOrigin(NSPoint(x: end - Theme.Space.m - action.frame.width, y: (bounds.height - action.frame.height) / 2))
        let discardEnd = action.isHidden ? end - Theme.Space.m : action.frame.minX - Theme.Space.s
        discard.setFrameOrigin(NSPoint(x: discardEnd - discard.frame.width, y: (bounds.height - discard.frame.height) / 2))
        let labelStart = DiffNoticeView.textX + sideInsets.leading
        let labelEnd = ([action, discard].filter { !$0.isHidden }.map(\.frame.minX).min() ?? end) - Theme.Space.m
        let labelHeight = label.fittingSize.height
        label.frame = NSRect(x: labelStart, y: (bounds.height - labelHeight) / 2, width: max(labelEnd - labelStart, 0), height: labelHeight)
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
        label.stringValue = hunk.section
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
