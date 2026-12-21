import GitBonsaiCore
import AppKit
import GitEngine
import Foundation

/// The interactive rebase sheet: the branch and its target in the title, the steps newest on top and the resulting history side by side on one grid, the message of the selected step
/// below both, hints and options at the bottom. Sizes come from `Theme.InteractiveRebase` and hold through Auto Layout at any size between the sheet's limits. It returns the plan to run, or nil when cancelled.
@MainActor
final class InteractiveRebaseSheet: NSObject, NSTextViewDelegate {
    private typealias M = Theme.InteractiveRebase

    private let model: InteractiveRebaseUseCase.Model
    private let window: NSWindow
    private let list: RebaseStepList
    private let preview = RebasePreviewView()
    private let messageView: NSTextView
    private let messageScroll: TextArea
    private let messageCaption = NSTextField(labelWithString: "")
    private let summary = NSTextField(labelWithString: "")
    private let problem = NSTextField(labelWithString: "")
    /// Published commits are only mentioned, quietly: the push asks before `--force-with-lease`.
    private let hint = NSTextField(labelWithString: "")
    private var updateRefsBox: NSButton?
    private let startButton = NSButton(title: String(localized: "rebase.sheet.start", defaultValue: "Start Rebase", bundle: .module), target: nil, action: nil)
    private let cancelButton = NSButton(title: String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module), target: nil, action: nil)
    /// The step whose message the editor shows.
    private var messageIndex: Int?

    init(model: InteractiveRebaseUseCase.Model, columnStore: ColumnStore) {
        self.model = model
        list = RebaseStepList(model: model, store: columnStore)
        messageScroll = TextArea()
        messageView = messageScroll.textView

        window = NSWindow(contentRect: NSRect(origin: .zero, size: M.size), styleMask: [.titled, .resizable, .docModalWindow], backing: .buffered, defer: false)
        super.init()
        window.contentMinSize = M.minimumSize
        window.contentMaxSize = M.maximumSize
        window.title = String(localized: "rebase.sheet.title", defaultValue: "Interactive Rebase", bundle: .module)
        window.contentView = FillView(color: Theme.surface1)

        build()
        model.onChange = { [weak self] in self?.modelChanged() }
        list.onSelect = { [weak self] index in self?.showMessage(of: index) }
        reload()
    }

    /// Shows the sheet on `parent` and waits for the answer.
    func run(on parent: NSWindow) async -> RebasePlan? {
        window.initialFirstResponder = list.table
        let response = await window.runSheet(on: parent)
        return response == .OK ? model.plan : nil
    }

    // MARK: Layout

    private func build() {
        let title = NSTextField(labelWithString: "")
        title.font = Theme.title
        title.textColor = Theme.ink
        // Reads like the menu entry the sheet comes from; the target is named, as "this Commit" would say nothing here.
        let target = model.namedRef?.pill ?? model.targetCommit.id.pill
        title.setText(LocalizedStringResource("rebase.sheet.heading", defaultValue: "Interactive Rebase \(model.branch.pill) onto \(target)", bundle: .module))
        title.lineBreakMode = .byTruncatingTail
        title.allowsExpansionToolTips = true
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let keys = NSTextField(labelWithString: String(localized: "rebase.sheet.hint", defaultValue: "Newest on top · drag or ⌥↑ ⌥↓ to move, p r e s f d to choose the action · column edges can be dragged", bundle: .module))
        keys.font = Theme.caption
        keys.textColor = Theme.inkMuted
        keys.lineBreakMode = .byTruncatingTail
        keys.allowsExpansionToolTips = true
        keys.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let listFrame = RebaseCardView(content: list.scrollView)
        let caption = CaptionBarView()
        caption.title = String(localized: "rebase.sheet.resultCaption", defaultValue: "Result, newest on top", bundle: .module, comment: "Caption above the preview of the history after the rebase.")
        let previewScroll = NSScrollView()
        previewScroll.documentView = preview
        previewScroll.hasVerticalScroller = true
        previewScroll.autohidesScrollers = true
        previewScroll.drawsBackground = false
        preview.translatesAutoresizingMaskIntoConstraints = false
        let previewStack = NSStackView(views: [caption, previewScroll])
        previewStack.orientation = .vertical
        previewStack.spacing = 0
        let previewFrame = RebaseCardView(content: previewStack)

        messageCaption.font = Theme.caption
        messageCaption.textColor = Theme.inkMuted
        messageCaption.lineBreakMode = .byTruncatingTail
        messageCaption.allowsExpansionToolTips = true
        messageCaption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        messageView.isAutomaticQuoteSubstitutionEnabled = false
        messageView.isAutomaticDashSubstitutionEnabled = false
        messageView.delegate = self
        messageView.setAccessibilityLabel(String(localized: "rebase.sheet.messageAccessibility", defaultValue: "Commit message", bundle: .module))

        // Every note keeps one line, so nothing moves when one appears or changes.
        for label in [summary, problem, hint] {
            label.font = Theme.caption
            label.textColor = Theme.inkMuted
            label.lineBreakMode = .byTruncatingTail
            label.allowsExpansionToolTips = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        var options: [NSView] = []
        do {
            // Always there, disabled without stacked branches, so another base never changes the layout.
            let box = NSButton(checkboxWithTitle: String(localized: "rebase.sheet.updateRefs", defaultValue: "Move dependent branches along (--update-refs)", bundle: .module), target: self, action: #selector(updateRefsChanged(_:)))
            box.toolTip = String(localized: "rebase.sheet.updateRefsToolTip", defaultValue: "Branches that point to commits in the range move with their commits", bundle: .module)
            updateRefsBox = box
            options.append(box)
        }
        let notes = NSStackView(views: [summary, problem, hint] + options)
        notes.orientation = .vertical
        notes.alignment = .leading
        notes.spacing = Theme.Space.xs
        notes.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        startButton.target = self
        startButton.action = #selector(start)
        startButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancelButton, startButton])
        buttons.spacing = Theme.Space.s

        let root = window.contentView!
        let parts: [NSView] = [title, keys, listFrame, previewFrame, messageCaption, messageScroll, notes, buttons]
        for part in parts {
            part.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(part)
        }
        let previewWidth = previewFrame.widthAnchor.constraint(equalToConstant: M.previewWidth)
        previewWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: M.inset),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: M.inset),
            title.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -M.inset),
            keys.topAnchor.constraint(equalTo: title.bottomAnchor, constant: Theme.Space.s),
            keys.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            keys.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -M.inset),

            // List and preview: the same top and bottom edges.
            listFrame.topAnchor.constraint(equalTo: keys.bottomAnchor, constant: M.spacing),
            listFrame.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            listFrame.widthAnchor.constraint(greaterThanOrEqualToConstant: M.minimumListWidth),
            listFrame.heightAnchor.constraint(greaterThanOrEqualToConstant: M.headerHeight + M.minimumVisibleRows * M.rowHeight),
            previewFrame.topAnchor.constraint(equalTo: listFrame.topAnchor),
            previewFrame.bottomAnchor.constraint(equalTo: listFrame.bottomAnchor),
            previewFrame.leadingAnchor.constraint(equalTo: listFrame.trailingAnchor, constant: M.spacing),
            previewFrame.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -M.inset),
            previewFrame.widthAnchor.constraint(greaterThanOrEqualToConstant: M.minimumPreviewWidth),
            previewWidth,
            caption.heightAnchor.constraint(equalToConstant: M.headerHeight),
            preview.topAnchor.constraint(equalTo: previewScroll.contentView.topAnchor),
            preview.leadingAnchor.constraint(equalTo: previewScroll.contentView.leadingAnchor),
            preview.widthAnchor.constraint(equalTo: previewScroll.contentView.widthAnchor),

            // The editor spans both and keeps its height; long messages scroll inside it.
            messageCaption.topAnchor.constraint(equalTo: listFrame.bottomAnchor, constant: M.spacing),
            messageCaption.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            messageCaption.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -M.inset),
            messageScroll.topAnchor.constraint(equalTo: messageCaption.bottomAnchor, constant: Theme.Space.xs),
            messageScroll.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            messageScroll.trailingAnchor.constraint(equalTo: previewFrame.trailingAnchor),
            messageScroll.heightAnchor.constraint(equalToConstant: M.messageHeight),

            notes.topAnchor.constraint(equalTo: messageScroll.bottomAnchor, constant: M.spacing),
            notes.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            notes.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -M.spacing),
            notes.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -M.inset),
            buttons.trailingAnchor.constraint(equalTo: previewFrame.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: notes.bottomAnchor),
        ])
        updateRefsBox?.state = model.plan.updateRefs ? .on : .off
    }

    /// "3 commits afterwards, 1 dropped"; for an unchanged list onto another commit, how many move there.
    private var summaryText: RefString {
        let unchanged = model.isUnchanged
        if unchanged && model.plan.movesBase {
            return RefString(LocalizedStringResource("rebase.summary.moveOnto", defaultValue: "\(model.original.count) commits move onto \(InteractiveRebaseUseCase.Model.targetName(model.namedRef).marked)", bundle: .module))
        }
        if unchanged {
            return RefString(LocalizedStringResource("rebase.sheet.nothingChanged", defaultValue: "Nothing changed", bundle: .module))
        }
        let dropped = model.plan.steps.filter { $0.action == .drop }.count
        let resulting = model.plan.result.count
        // Each count is a complete item of its own, listed like a status line.
        var parts = [String(localized: "rebase.summary.commitsAfterwards", defaultValue: "\(resulting) commits afterwards", bundle: .module, comment: "Rebase sheet summary: how many commits the branch has after the rebase.")]
        if dropped > 0 { parts.append(String(localized: "rebase.summary.dropped", defaultValue: "\(dropped) dropped", bundle: .module, comment: "Rebase sheet summary: how many commits are dropped.")) }
        let folded = model.plan.steps.filter { $0.action.foldsIntoPrevious }.count
        if folded > 0 { parts.append(String(localized: "rebase.summary.combined", defaultValue: "\(folded) combined", bundle: .module, comment: "Rebase sheet summary: how many commits squash or fixup into the commit below.")) }
        return RefString(verbatim: parts.joined(separator: ", "))
    }

    /// Why the plan cannot start, in the sheet's words.
    private var planProblemText: RefString? {
        switch model.plan.problem {
        case let .nothingToFoldInto(commit)?: RefString(LocalizedStringResource("rebase.error.cannotFold", defaultValue: "\(commit.id.pill) can’t fold into the commit below: no commit stays below it.", bundle: .module))
        case let .emptyMessage(commit)?: RefString(LocalizedStringResource("rebase.error.emptyMessage", defaultValue: "The commit from \(commit.id.pill) needs a message.", bundle: .module))
        // A plan reports only the two above; the other errors come from reading or running a rebase.
        default: nil
        }
    }

    // MARK: Updates

    /// Fills the rows and selects the newest one.
    private func reload() {
        list.table.reloadData()
        list.applyColumns()
        list.selectNewest()
        let merges = model.range.flattenedMerges
        let flattened = merges == 0 ? nil : String(localized: "rebase.sheet.mergesFlattened", defaultValue: "\(merges) merges in the range are flattened, as git rebase does without --rebase-merges", bundle: .module)
        // Two independent hints, each a complete sentence.
        let squashed = model.squashedInto.map { RefString(LocalizedStringResource("rebase.sheet.squashedDropped", defaultValue: "Commits squash-merged in \($0.pill) start as drop", bundle: .module)).marked }
        let hintText = RefString(marked: [squashed, model.published?.text.marked, flattened].compactMap { $0 }.joined(separator: " · "))
        hint.setText(hintText)
        hint.toolTip = hintText.plain
        updateRefsBox?.isEnabled = !model.plan.branches.isEmpty
        updateRefsBox?.state = model.plan.updateRefs ? .on : .off
        modelChanged()
    }

    private func modelChanged() {
        list.refresh()
        preview.show(model)
        summary.setText(summaryText)
        updateStartButton()

        let problemText = planProblemText ?? (model.plan.dropsEverything ? RefString(LocalizedStringResource("rebase.sheet.allDropped", defaultValue: "All commits dropped: \(model.branch.pill) will be reset to \(model.targetCommit.id.pill).", bundle: .module)) : nil)
        problem.textColor = model.plan.problem == nil ? Theme.ochre : Theme.persimmon
        problem.setText(problemText ?? RefString(verbatim: " "))
        problem.toolTip = problemText?.plain

        // The editor keeps what is being typed; a change elsewhere, such as squash on another row, shows the new group message.
        if window.firstResponder !== messageView { showMessage(of: list.selectedIndex) }
    }

    private func showMessage(of index: Int?) {
        messageIndex = index
        guard let index, model.steps.indices.contains(index), let commit = model.steps[index].commit else {
            messageCaption.stringValue = String(localized: "rebase.sheet.message", defaultValue: "Message", bundle: .module, comment: "Caption above the commit message editor; also a column header.")
            setMessage("", editable: false)
            return
        }
        let head = model.groupHead(of: index)?.commit
        let editable = model.isMessageEditable(forGroupOf: index)
        let folded = model.plan.groups.first { $0.first?.commit?.id == head?.id }.map { $0.count - 1 } ?? 0
        switch (model.steps[index].action, head) {
        case (.drop, _), (_, nil):
            messageCaption.setText(LocalizedStringResource("rebase.sheet.messageDropped", defaultValue: "\(commit.id.pill) is dropped", bundle: .module))
        case let (_, head?) where folded > 0 && editable:
            messageCaption.setText(LocalizedStringResource("rebase.sheet.messageCombined", defaultValue: "Message of \(head.id.pill) with \(folded) combined commits", bundle: .module))
        case let (_, head?) where folded > 0:
            messageCaption.setText(LocalizedStringResource("rebase.sheet.messageCombinedFixup", defaultValue: "Message of \(head.id.pill) with \(folded) combined commits (fixup keeps it)", bundle: .module))
        case let (.reword, head?):
            messageCaption.setText(LocalizedStringResource("rebase.sheet.messageNew", defaultValue: "New message for \(head.id.pill)", bundle: .module))
        case let (_, head?):
            messageCaption.setText(LocalizedStringResource("rebase.sheet.messageKept", defaultValue: "Message of \(head.id.pill); choose reword to change it", bundle: .module))
        }
        setMessage(model.message(forGroupOf: index) ?? commit.message, editable: editable)
    }

    private func setMessage(_ text: String, editable: Bool) {
        if messageView.string != text { messageView.string = text }
        messageView.isEditable = editable
        messageView.textColor = editable ? Theme.ink : Theme.inkMuted
    }

    func textDidChange(_ notification: Notification) {
        guard let messageIndex else { return }
        model.setMessage(messageView.string, forGroupOf: messageIndex)
    }

    func textDidEndEditing(_ notification: Notification) {
        showMessage(of: list.selectedIndex)
    }

    @objc private func updateRefsChanged(_ sender: NSButton) { model.setUpdateRefs(sender.state == .on) }

    private func updateStartButton() {
        startButton.isEnabled = model.canStart
    }

    @objc private func start() {
        guard startButton.isEnabled else { return }
        window.endSheet(with: .OK)
    }

    @objc private func cancel() {
        window.endSheet(with: .cancel)
    }
}

/// A list of the sheet as a soft card: rounded, on its own ground and without a frame, its content clipped to the corners.
final class RebaseCardView: NSView {
    init(content: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Theme.Radius.lg
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        Self.fill(bounds)
    }

    /// The card's ground, also for what is drawn hollow on it.
    static func fill(_ rect: NSRect) {
        Theme.surface1.setFill()
        rect.fill()
        Theme.ink.withAlphaComponent(Theme.InteractiveRebase.cardWash).setFill()
        rect.fill(using: .sourceOver)
    }
}
