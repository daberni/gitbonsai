import GitBonsaiCore
import AppKit
import GitEngine
import Hosting

/// The right panel. It has no tabs: it follows the selection in the history (a commit, or the working directory).
/// The block that describes the selection stays fixed at the top; only the files below it scroll, so the panel has one scroller.
final class DetailView: NSView {
    private typealias M = Theme.Detail
    var onNavigate: ((ObjectName) -> Void)?
    /// "Discard all": the trash in the working directory's title.
    var onDiscardAll: ((StagingUseCase.DiscardScope) -> Void)?
    /// Whether the shown commit's message can be edited; nil offers nothing, for commits off the current branch's line.
    var messageAccess: ((Commit) -> InteractiveRebaseUseCase.RewordAccess?)?
    /// A click on an editable message asks to edit it.
    var onEditMessage: (() -> Void)?
    /// The pull requests of the branches that point at a commit.
    var pullRequestsAt: ((ObjectName) -> [PullRequest])?
    /// The shown commit's pull request rows, rebuilt in place when the pull requests change.
    var pullRequestBlock: (commitID: ObjectName, stack: NSStackView)?
    var pullRequestTargets: [URL] = []
    /// The file sections below the header, their list and their loading.
    private(set) var model: DetailViewModel
    let files: DetailFilesController

    /// The fixed block: title line, message, people, or what a comparison compares.
    private let stack = NSStackView()
    /// The files, the one part that scrolls.
    private let filesStack = FlippedStack()
    private let filesScroll = NSScrollView()
    var parentTargets: [ObjectName] = []
    var copySHA = (full: "", short: "")
    var copyButton: NSButton?
    var parentLinks: [NSButton] = []
    private var isShowingWorkingDirectory = false
    /// The shown commit's subject and body labels, which the message editor takes the place of.
    var message: (commitID: ObjectName, views: [NSView])?
    private(set) var messageEditor: CommitMessageEditor?
    /// The outline around an editable message, shown only while the pointer is over it.
    var messageOutline: NSView?
    /// The title line: the title with the SHA (or the working directory's trash) at the left, the parent links at its right end, in the same place for every row.
    private(set) var titleRow: (lead: NSStackView, parents: NSStackView)?
    /// Where the title line starts; the commit pill moves it so its glyph lines up with the text below.
    private(set) var titleInset: (top: NSLayoutConstraint, leading: NSLayoutConstraint)?
    /// Puts the parent links on the title's baseline; the working directory's trash, which has no text, gives it up and sits on the links instead.
    private var parentsBaseline: NSLayoutConstraint?

    override var isFlipped: Bool { true }

    /// Pictures of the commit's people.
    let avatars: AvatarStore
    let copier: CopyCommands

    /// The tab shows another worktree; the panel shows something new right after.
    func use(_ newModel: DetailViewModel) {
        model = newModel
        files.use(newModel)
    }

    init(model: DetailViewModel, avatars: AvatarStore, copier: CopyCommands) {
        self.model = model
        files = DetailFilesController(model: model)
        self.avatars = avatars
        self.copier = copier
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = M.spacing
        // The divider closes the fixed block; the files scroll right up to it.
        stack.edgeInsets = NSEdgeInsets(top: 0, left: M.padding, bottom: 0, right: M.padding)
        stack.translatesAutoresizingMaskIntoConstraints = false
        // The fixed block keeps its height; the files take what is left.
        stack.setContentHuggingPriority(.required, for: .vertical)
        stack.setContentCompressionResistancePriority(.required, for: .vertical)
        filesStack.orientation = .vertical
        filesStack.alignment = .leading
        filesStack.spacing = M.spacing
        filesStack.edgeInsets = NSEdgeInsets(top: M.padding, left: M.padding, bottom: Theme.Space.s, right: 0)
        filesStack.translatesAutoresizingMaskIntoConstraints = false
        filesScroll.documentView = filesStack
        filesScroll.hasVerticalScroller = true
        // The panel's glass shows through.
        filesScroll.drawsBackground = false
        filesScroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        addSubview(filesScroll)
        let clip = filesScroll.contentView
        // The files end where the divider does; a scroller that is always shown is a little wider than the padding and moves them in.
        let filesEnd = filesStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -M.padding)
        filesEnd.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            filesScroll.topAnchor.constraint(equalTo: stack.bottomAnchor),
            filesScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            // The scroller stands in the panel's padding: one that hides by itself takes no room and would cover the switch and the rows' buttons.
            filesScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            filesScroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            filesStack.topAnchor.constraint(equalTo: clip.topAnchor),
            filesStack.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            filesStack.trailingAnchor.constraint(lessThanOrEqualTo: clip.trailingAnchor),
            filesEnd,
        ])
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Outline on hover

    /// One area for the whole panel: the pointer's place is compared with the message's frame on every move, so moving fast in and out never leaves the outline in the wrong state.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateOutline(at: event.locationInWindow)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        updateOutline(at: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        updateOutline(at: nil)
    }

    private func updateOutline(at location: NSPoint?) {
        guard let outline = messageOutline, messageEditor == nil else { return }
        let views = message?.views ?? []
        let inside = location.map { point in views.contains { $0.superview != nil && $0.bounds.contains($0.convert(point, from: nil)) } } ?? false
        let alpha: CGFloat = inside ? 1 : 0
        if outline.alphaValue != alpha { outline.animator().alphaValue = alpha }
    }

    /// `title` nil leaves the header to the commit's pill, or empty for the working directory.
    func reset(title: String?) {
        isShowingWorkingDirectory = false
        message = nil
        messageEditor = nil
        messageOutline = nil
        files.reset()
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        filesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let header = label("", font: Theme.label, color: Theme.inkMuted)
        header.attributedStringValue = NSAttributedString(string: title?.uppercased(with: AppLanguage.locale) ?? "", attributes: [.font: Theme.label, .foregroundColor: Theme.inkMuted, .kern: Theme.labelKern])
        // The title gives way first when the SHA and parents do not fit beside it.
        header.lineBreakMode = .byTruncatingTail
        header.allowsExpansionToolTips = true
        header.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        func line(_ views: [NSView]) -> NSStackView {
            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.alignment = .firstBaseline
            row.spacing = Theme.Space.s
            row.translatesAutoresizingMaskIntoConstraints = false
            return row
        }
        let lead = line(title == nil ? [] : [header])
        let parents = line([])
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(lead)
        box.addSubview(parents)
        let top = lead.topAnchor.constraint(equalTo: box.topAnchor, constant: M.padding - Theme.Space.xs)
        let leading = lead.leadingAnchor.constraint(equalTo: box.leadingAnchor)
        titleInset = (top, leading)
        let baseline = parents.firstBaselineAnchor.constraint(equalTo: lead.firstBaselineAnchor)
        parentsBaseline = baseline
        NSLayoutConstraint.activate([
            top,
            lead.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            leading,
            baseline,
            parents.leadingAnchor.constraint(greaterThanOrEqualTo: lead.trailingAnchor, constant: Theme.Space.m),
            parents.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        stack.addArrangedSubview(box)
        box.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * M.padding).isActive = true
        titleRow = (lead, parents)
    }

    func label(_ string: String, font: NSFont, color: NSColor, wraps: Bool = false) -> NSTextField {
        Self.makeLabel(string, font: font, color: color, wraps: wraps)
    }

    static func makeLabel(_ string: String, font: NSFont, color: NSColor, wraps: Bool = false) -> NSTextField {
        let field = wraps ? NSTextField(wrappingLabelWithString: string) : NSTextField(labelWithString: string)
        field.font = font
        field.textColor = color
        field.isSelectable = false
        field.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingMiddle
        field.allowsExpansionToolTips = !wraps
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func divider() -> NSView {
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = Theme.hairline
        line.translatesAutoresizingMaskIntoConstraints = false
        line.heightAnchor.constraint(equalToConstant: Theme.Stroke.hairline).isActive = true
        return line
    }

    func add(_ view: NSView, fill: Bool = true) {
        stack.addArrangedSubview(view)
        if fill { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * M.padding).isActive = true }
    }

    /// Adds below the fixed block, where the panel scrolls.
    func addScrolling(_ view: NSView, fill: Bool = true) {
        filesStack.addArrangedSubview(view)
        // Only the leading padding: the stack itself ends before the panel's padding at the right.
        if fill { view.widthAnchor.constraint(equalTo: filesStack.widthAnchor, constant: -M.padding).isActive = true }
    }

    /// Back to the first file, for a newly shown commit.
    func scrollFilesToTop() {
        filesScroll.contentView.scroll(to: .zero)
        filesScroll.reflectScrolledClipView(filesScroll.contentView)
    }

    // MARK: Message editing

    /// The message reaches into the panel's padding at the left, top and bottom by its own padding, so its text lines up with the rest; at the right it ends on the divider's edge, where its scroller sits like the files' below. The hover outline is the message's own frame.
    func addMessageRow(_ message: NSView, outline: HoverOutline?) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addConstrainedSubviews([outline, message].compactMap { $0 })
        let outset = Theme.Detail.MessageHover.outset
        NSLayoutConstraint.activate([
            message.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: -outset),
            message.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: M.scrollerKnobInset),
            message.topAnchor.constraint(equalTo: row.topAnchor, constant: -outset),
            message.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: outset),
        ])
        if let outline {
            NSLayoutConstraint.activate([
                outline.leadingAnchor.constraint(equalTo: message.leadingAnchor),
                outline.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                outline.topAnchor.constraint(equalTo: message.topAnchor),
                outline.bottomAnchor.constraint(equalTo: message.bottomAnchor),
            ])
        }
        add(row)
        // Text scrolled under the bottom padding still shows there, so the next row keeps the usual spacing from the message's own edge.
        stack.setCustomSpacing(M.spacing + outset, after: row)
        return row
    }

    /// The trash beside the working directory's title: discards staged and unstaged changes after asking.
    /// The trash takes the title's place at the start of the title line, centred on the capitals of the parent caption beside it.
    private func addDiscardAllButton() {
        guard let lead = titleRow?.lead else { return }
        let button = LinkButton(target: self, action: #selector(discardAllPressed(_:)))
        let configuration = NSImage.SymbolConfiguration(pointSize: Theme.Detail.DiscardAll.symbol, weight: .regular)
        let title = String(localized: "detail.workingDirectory.discardAll", defaultValue: "Discard all staged and unstaged changes…", bundle: .module)
        button.image = NSImage(systemSymbolName: "trash", accessibilityDescription: title)?.withSymbolConfiguration(configuration)
        button.imagePosition = .imageOnly
        button.contentTintColor = Theme.inkMuted
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.setAccessibilityIdentifier("detail.discardAll")
        lead.addArrangedSubview(button)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Theme.Detail.DiscardAll.button),
            button.heightAnchor.constraint(equalToConstant: Theme.Detail.DiscardAll.button),
        ])
        // An unborn branch has no parent to line up with.
        guard let caption = titleRow?.parents.arrangedSubviews.first else { return }
        parentsBaseline?.isActive = false
        button.centerYAnchor.constraint(equalTo: caption.firstBaselineAnchor, constant: -Theme.caption.capHeight / 2).isActive = true
    }

    @objc private func discardAllPressed(_ sender: NSButton) {
        onDiscardAll?(.everything)
    }

    /// Puts an editor where the subject and body of `commitID` are; nil when another commit is shown.
    func beginEditingMessage(of commitID: ObjectName, message text: String) -> (any MessageEditor)? {
        guard messageEditor == nil, let message, message.commitID == commitID, let first = message.views.first, let index = stack.arrangedSubviews.firstIndex(of: first) else { return nil }
        let shown = message.views.reduce(NSRect.null) { $0.union($1.frame) }
        let editor = CommitMessageEditor(message: text, height: shown.isNull ? nil : shown.height)
        message.views.forEach { $0.removeFromSuperview() }
        stack.insertArrangedSubview(editor, at: index)
        editor.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * M.padding).isActive = true
        messageEditor = editor
        layoutSubtreeIfNeeded()
        return editor
    }

    func refuseEditing() {
        NSSound.beep()
    }

    /// Puts the subject and body back in place of the editor.
    func endEditingMessage() {
        guard let editor = messageEditor, let message, let index = stack.arrangedSubviews.firstIndex(of: editor) else { return }
        editor.removeFromSuperview()
        for (offset, view) in message.views.enumerated() {
            stack.insertArrangedSubview(view, at: index + offset)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * M.padding).isActive = true
        }
        messageEditor = nil
    }

    // MARK: Working directory

    /// The file list appears with its line counts; shown again for a changed status, the panel stays and the list is replaced once the new counts are known, in one step.
    func showWorkingDirectory(status: RepositoryStatus) {
        let head = status.head?.commit
        let isUpdate = isShowingWorkingDirectory && files.list != nil && parentTargets == (head.map { [$0] } ?? [])
        let list: FileListView
        if isUpdate, let shown = files.list {
            list = shown
        } else {
            reset(title: nil)
            isShowingWorkingDirectory = true
            addMeta(commit: nil, parents: head.map { [$0] } ?? [])
            addDiscardAllButton()
            addScrolling(files.makeSummary())
            list = makeFileList()
        }
        files.loadWorkingDirectory(status: status, into: list, isUpdate: isUpdate)
    }

    func makeFileList() -> FileListView {
        let list = files.makeList()
        addScrolling(list)
        return list
    }

    func showNothing() {
        reset(title: String(localized: "detail.selection.title", defaultValue: "Selection", bundle: .module, comment: "Detail panel title when nothing is selected"))
    }
}

extension DetailView: MessageEditingHost {}
