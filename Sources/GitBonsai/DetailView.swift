import GitBonsaiCore
import AppKit
import GitEngine
import Hosting

/// The right panel. It has no tabs: it follows the selection in the history (a commit, or the working directory).
final class DetailView: NSView {
    private typealias M = Theme.Detail
    var onNavigate: ((ObjectName) -> Void)?
    /// "Discard all": the trash in the working directory's title.
    var onDiscardAll: ((StagingUseCase.DiscardScope) -> Void)?
    /// Whether the shown commit's message can be edited; nil offers nothing, for commits off the current branch's line.
    var messageAccess: ((Commit) -> InteractiveRebaseUseCase.RewordAccess?)?
    /// The pencil or a double click on the subject asks to edit the shown commit's message.
    var onEditMessage: (() -> Void)?
    /// The pull requests of the branches that point at a commit.
    var pullRequestsAt: ((ObjectName) -> [PullRequest])?
    /// The shown commit's pull request rows, rebuilt in place when the pull requests change.
    var pullRequestBlock: (commitID: ObjectName, stack: NSStackView)?
    var pullRequestTargets: [URL] = []
    /// The file sections below the header, their list and their loading.
    private(set) var model: DetailViewModel
    let files: DetailFilesController

    private let stack = NSStackView()
    var parentTargets: [ObjectName] = []
    var copySHA = (full: "", short: "")
    var copyButton: NSButton?
    var parentLinks: [NSButton] = []
    private var isShowingWorkingDirectory = false
    /// The shown commit's subject and body labels, which the message editor takes the place of.
    var message: (commitID: ObjectName, views: [NSView])?
    private(set) var messageEditor: CommitMessageEditor?
    var subjectLabel: NSTextField?
    /// The title line: the title with the SHA (or the working directory's trash) at the left, the parent links at its right end, in the same place for every row.
    var titleRow: (lead: NSStackView, parents: NSStackView)?
    /// Where the title line starts; the commit pill moves it so its glyph lines up with the text below.
    var titleInset: (top: NSLayoutConstraint, leading: NSLayoutConstraint)?
    /// Puts the parent links on the title's baseline; the working directory's trash, which has no text, gives it up and sits on the links instead.
    var parentsBaseline: NSLayoutConstraint?

    override var isFlipped: Bool { true }

    /// Pictures of the commit's people.
    let avatars: AvatarStore
    let pasteboard: Pasteboard

    /// The tab shows another worktree; the panel shows something new right after.
    func use(_ newModel: DetailViewModel) {
        model = newModel
        files.use(newModel)
    }

    init(model: DetailViewModel, avatars: AvatarStore, pasteboard: Pasteboard) {
        self.model = model
        files = DetailFilesController(model: model)
        self.avatars = avatars
        self.pasteboard = pasteboard
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = M.spacing
        stack.edgeInsets = NSEdgeInsets(top: 0, left: M.padding, bottom: M.padding, right: M.padding)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// `title` nil leaves the header to the commit's pill, or empty for the working directory.
    func reset(title: String?) {
        isShowingWorkingDirectory = false
        message = nil
        messageEditor = nil
        subjectLabel = nil
        files.reset()
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let header = label("", font: Theme.label, color: Theme.inkMuted)
        header.attributedStringValue = NSAttributedString(string: title?.uppercased(with: AppLanguage.locale) ?? "", attributes: [.font: Theme.label, .foregroundColor: Theme.inkMuted, .kern: Theme.labelKern])
        // The title gives way first when the SHA and parents do not fit beside it.
        header.lineBreakMode = .byTruncatingTail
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
        field.isSelectable = wraps
        field.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingMiddle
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

    // MARK: Message editing

    /// The pencil after the subject, where editing the message belongs; disabled with the reason as tooltip where the message cannot be edited.
    func editButton(access: InteractiveRebaseUseCase.RewordAccess) -> NSButton {
        let button = LinkButton(target: self, action: #selector(editMessagePressed(_:)))
        button.image = Glyph.pencil.templateImage(size: Theme.MessageEditor.pencil, accessibilityDescription: CommandSpec.editMessage.title.text)
        button.imagePosition = .imageOnly
        button.contentTintColor = Theme.inkMuted
        switch access {
        case .allowed:
            button.toolTip = String(localized: "detail.commit.editToolTip", defaultValue: "Edit message (\(CommandShortcut.editMessage.display))", bundle: .module)
        case let .disabled(blocker):
            button.isEnabled = false
            let reason = blocker.reason
            button.toolTip = String(localized: "detail.commit.editDisabledToolTip", defaultValue: "Can’t edit the message: \(reason)", bundle: .module)
        }
        return button
    }

    /// The subject with the pencil at the right, centred on the capitals of its first line; the editor replaces both.
    func subjectRow(_ subject: NSTextField, edit button: NSButton) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        for view in [subject, button] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        NSLayoutConstraint.activate([
            subject.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            subject.topAnchor.constraint(equalTo: row.topAnchor),
            subject.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            subject.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -Theme.Space.s),
            button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: subject.firstBaselineAnchor, constant: -Theme.title.capHeight / 2),
            button.widthAnchor.constraint(equalToConstant: Theme.MessageEditor.pencil),
            button.heightAnchor.constraint(equalToConstant: Theme.MessageEditor.pencil),
        ])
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

    @objc private func editMessagePressed(_ sender: NSButton) {
        onEditMessage?()
    }

    /// Puts an editor where the subject and body of `commitID` are; nil when another commit is shown.
    func beginEditingMessage(of commitID: ObjectName, message text: String) -> (any MessageEditor)? {
        guard messageEditor == nil, let message, message.commitID == commitID, let first = message.views.first, let index = stack.arrangedSubviews.firstIndex(of: first) else { return nil }
        let editor = CommitMessageEditor(message: text)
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
            list = makeFileList()
        }
        files.loadWorkingDirectory(status: status, into: list, isUpdate: isUpdate)
    }

    func makeFileList() -> FileListView {
        let list = files.makeList()
        add(list)
        return list
    }

    func showNothing() {
        reset(title: String(localized: "detail.selection.title", defaultValue: "Selection", bundle: .module, comment: "Detail panel title when nothing is selected"))
    }
}

extension DetailView: MessageEditingHost {}
