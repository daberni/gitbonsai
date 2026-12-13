import GitBonsaiCore
import AppKit
import GitEngine

/// The header of one commit: subject, body, trailers, author, committer and co-authors, SHA and parents, then its files.
extension DetailView {
    private typealias M = Theme.Detail

    // MARK: Commit

    /// The header is known at once and replaces the old one; the file sections follow once git has answered.
    /// A stash names only the commit it was made on as its parent.
    func show(commit: Commit, strand: NSColor, isStash: Bool = false) {
        let repository = model.repository
        let previous = files.commitSection
        pullRequestBlock = nil
        reset(title: nil)
        let access = messageAccess?(commit)
        addMeta(commit: (commit.id, commit.shortID), parents: isStash ? Array(commit.parents.prefix(1)) : commit.parents)
        if !isStash { addBranchCount(of: commit.id) }
        // Trailers read as data, not prose: co-authors join the people below, the rest form a key/value block.
        let body = CommitTrailer.body(commit.body, without: commit.trailers).trimmingCharacters(in: .whitespacesAndNewlines)
        // An editable message is a click target rather than selectable text: the pointer over it outlines it, a click opens the editor.
        let text = CommitMessageView(subject: commit.subject, body: body, isSelectable: access != .allowed, padding: NSEdgeInsets(top: M.MessageHover.outset, left: M.MessageHover.outset, bottom: M.MessageHover.outset, right: M.MessageHover.outset + M.scrollerKnobInset))
        switch access {
        case .allowed:
            text.onClick = { [weak self] in self?.onEditMessage?() }
            text.toolTip = String(localized: "detail.commit.messageToolTip", defaultValue: "Click to edit the message (\(CommandShortcut.editMessage.display))", bundle: .module)
        case let .disabled(blocker):
            let reason = blocker.reason
            text.toolTip = String(localized: "detail.commit.editDisabledToolTip", defaultValue: "Can’t edit the message: \(reason)", bundle: .module)
        case nil:
            break
        }
        let outline = access == .allowed ? HoverOutline() : nil
        let messageLine = addMessageRow(text, outline: outline)
        var messageViews: [NSView] = [messageLine]
        let otherTrailers = commit.trailers.filter { !$0.isCoAuthor }
        if !otherTrailers.isEmpty {
            let block = trailerBlock(otherTrailers)
            add(block, fill: false)
            messageViews.append(block)
        }
        message = (commit.id, messageViews)
        messageOutline = outline

        // One person who wrote and committed gets one row, with both dates when they differ; different people get a row each.
        let samePerson = commit.authorName == commit.committerName && commit.authorEmail == commit.committerEmail
        let sameTime = abs(commit.authorDate.timeIntervalSince(commit.committerDate)) < 1
        let authorAvatar = AvatarView.Source(email: commit.authorEmail, commit: commit.id, repository: repository, store: avatars)
        let authored = String(localized: "detail.commit.authored", defaultValue: "Authored", bundle: .module, comment: "Detail panel: role of the commit's author, followed by the date")
        let committed = String(localized: "detail.commit.committed", defaultValue: "Committed", bundle: .module, comment: "Detail panel: role of the commit's committer, followed by the date")
        if samePerson && sameTime {
            let role = String(localized: "detail.commit.authoredAndCommitted", defaultValue: "Authored and committed", bundle: .module, comment: "Detail panel: role of the one person who wrote and committed a commit, followed by the date")
            add(person(commit.authorName, detail: "\(role) \(DateText.relative(commit.authorDate))", toolTip: DateText.exact(commit.authorDate), ring: strand, avatar: authorAvatar))
        } else if samePerson {
            let authoredDate = DateText.relative(commit.authorDate)
            let committedDate = DateText.relative(commit.committerDate)
            let detail = String(localized: "detail.commit.authoredThenCommitted", defaultValue: "Authored \(authoredDate) · Committed \(committedDate)", bundle: .module, comment: "Detail panel: one person wrote and later committed a commit; the arguments are relative dates")
            let toolTip = "\(authored): \(DateText.exact(commit.authorDate))\n\(committed): \(DateText.exact(commit.committerDate))"
            add(person(commit.authorName, detail: detail, toolTip: toolTip, ring: strand, avatar: authorAvatar))
        } else {
            add(person(commit.authorName, detail: "\(authored) \(DateText.relative(commit.authorDate))", toolTip: DateText.exact(commit.authorDate), ring: strand, avatar: authorAvatar))
            add(person(commit.committerName, detail: "\(committed) \(DateText.relative(commit.committerDate))", toolTip: DateText.exact(commit.committerDate), ring: Theme.hairline, avatar: AvatarView.Source(email: commit.committerEmail, commit: commit.id, repository: repository, store: avatars)))
        }
        for coAuthor in commit.coAuthors {
            let identity = coAuthor.person
            add(person(identity.name, detail: String(localized: "detail.commit.coAuthored", defaultValue: "Co-Author", bundle: .module, comment: "Detail panel: role of a person named in a Co-authored-by trailer"), toolTip: nil, ring: Theme.hairline, avatar: AvatarView.Source(email: identity.email, commit: commit.id, repository: repository, store: avatars)))
        }
        addPullRequests(of: commit.id)
        if !isStash, let actions = commitActions?(commit.id) { addActions(actions) }

        add(divider())

        let section = files.commitSection(for: commit.id, replacing: previous)
        addScrolling(section.header)
        addScrolling(section.list)
        if previous?.commitID != commit.id { scrollFilesToTop() }
        files.loadCommit(commit, isStash: isStash, into: section)
    }

    // MARK: Parts

    /// The SHA beside the panel's title and the parent links at the right of its title line, so the parent link sits in one place for commits, merges, stashes and the working directory, whose parent is HEAD.
    func addMeta(commit: (id: ObjectName, shortID: String)?, parents: [ObjectName]) {
        guard let row = titleRow?.lead, let parentRow = titleRow?.parents else { return }
        if let title = row.arrangedSubviews.first { row.setCustomSpacing(Theme.Space.m, after: title) }
        func keep(_ view: NSView, in row: NSStackView) {
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            view.setContentHuggingPriority(.required, for: .horizontal)
            row.addArrangedSubview(view)
        }
        if let commit {
            copySHA = (full: commit.id.rawValue, short: commit.shortID)
            let copy = LinkButton(target: self, action: #selector(copyCommitSHA(_:)))
            // The commit's pill names it, as in the history and in sheet titles.
            copy.attributedTitle = RefText.attributed(RefString(marked: commit.id.pill.marked), font: Theme.bodyMedium)
            // A button reports its baseline from its own font, not its attributed title's; the parents line up on it.
            copy.font = Theme.bodyMedium
            copy.imagePosition = .imageTrailing
            showCopyIcon(on: copy, copied: false)
            keep(copy, in: row)
            copyButton = copy
            // The pill's glyph, not its ground, sits on the panel's padding: flush with the text below and as far from the panel's top as from its side.
            let pill = RefText.PillMetrics(.commit, like: Theme.bodyMedium)
            let ring = pill.glyph * Theme.RefText.commitInset
            titleInset?.leading.constant = -pill.padding - ring
            titleInset?.top.constant = M.padding - Theme.Space.xs - (pill.height - pill.glyph) / 2 - ring
        } else {
            copyButton = nil
        }
        parentTargets = parents
        parentLinks = []
        if !parents.isEmpty {
            // After the title, the word before the parents gives way; the SHAs stay readable.
            let caption = label(parents.count == 1 ? String(localized: "detail.meta.parent", defaultValue: "Parent", bundle: .module, comment: "Label before the one parent SHA") : String(localized: "detail.meta.parents", defaultValue: "Parents", bundle: .module, comment: "Label before the parent SHAs of a merge"), font: Theme.caption, color: Theme.inkMuted)
            caption.lineBreakMode = .byTruncatingTail
            caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            parentRow.addArrangedSubview(caption)
        }
        for (index, parent) in parents.enumerated() {
            let link = LinkButton(target: self, action: #selector(openParent(_:)))
            link.tag = index
            link.font = Theme.monoSmall
            link.attributedTitle = NSAttributedString(string: parent.short, attributes: [.font: Theme.monoSmall, .foregroundColor: Theme.moss, .underlineStyle: NSUnderlineStyle.single.rawValue])
            link.toolTip = String(localized: "detail.meta.parentToolTip", defaultValue: "Jump to the parent commit in the graph", bundle: .module)
            keep(link, in: parentRow)
            parentLinks.append(link)
        }
    }

    /// A branch glyph with the number of branches that contain the commit, before the parents, once git has answered; its tooltip says it in words and names them. Nothing shows for a commit no branch contains.
    private func addBranchCount(of commitID: ObjectName) {
        guard let parentRow = titleRow?.parents else { return }
        let glyph = NSImageView()
        glyph.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: Theme.caption.pointSize, weight: .regular))
        glyph.contentTintColor = Theme.inkMuted
        let number = label("", font: Theme.caption, color: Theme.inkMuted)
        let count = NSStackView(views: [glyph, number])
        count.orientation = .horizontal
        count.alignment = .firstBaseline
        count.spacing = M.BranchCount.glyphGap
        count.setContentHuggingPriority(.required, for: .horizontal)
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        count.setAccessibilityElement(true)
        count.setAccessibilityRole(.staticText)
        count.setAccessibilityIdentifier("detail.meta.branchCount")
        count.isHidden = true
        parentRow.insertArrangedSubview(count, at: 0)
        model.loadBranches(containing: commitID) { [weak count, weak number, weak parentRow] branches in
            guard !branches.isEmpty, let count, let number, let parentRow else { return }
            let total = branches.count
            let sentence = String(localized: "detail.meta.branchCount", defaultValue: "In \(total) branches", bundle: .module, comment: "Detail panel: how many local and remote branches contain the commit; tooltip and accessibility label of the branch glyph before the parents")
            number.stringValue = total.formatted(.number.locale(AppLanguage.locale))
            count.toolTip = ([sentence] + branches.map(\.shortName)).joined(separator: "\n")
            count.setAccessibilityLabel(sentence)
            count.isHidden = false
            parentRow.setCustomSpacing(Theme.Space.m, after: count)
        }
    }

    /// `detail` is the role with its dates; a co-author's trailer has none.
    private func person(_ name: String, detail detailText: String, toolTip: String?, ring: NSColor, avatar source: AvatarView.Source) -> NSView {
        let avatar = AvatarView(initials: GraphRowView.initials(name), ring: ring, source: source)
        let nameLabel = label(name, font: Theme.body, color: Theme.ink)
        let detail = label(detailText, font: Theme.caption, color: Theme.inkMuted)
        detail.lineBreakMode = .byTruncatingTail
        detail.toolTip = toolTip
        let text = NSStackView(views: [nameLabel, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = M.personLineGap
        let row = NSStackView(views: [avatar, text])
        row.orientation = .horizontal
        row.spacing = M.spacing
        return row
    }

    /// Keys muted in one column, values selectable beside them, as git wrote them.
    private func trailerBlock(_ trailers: [CommitTrailer]) -> NSView {
        let rows = trailers.map { trailer -> [NSView] in
            let value = label(trailer.value, font: Theme.caption, color: Theme.ink)
            value.isSelectable = true
            value.lineBreakMode = .byTruncatingTail
            value.toolTip = trailer.line
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return [label(trailer.key, font: Theme.caption, color: Theme.inkMuted), value]
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = M.trailerRowGap
        grid.columnSpacing = Theme.Space.s
        grid.setAccessibilityIdentifier("detail.commit.trailers")
        return grid
    }

    /// A click copies the full SHA, ⌥-click the short one; the icon turns into a checkmark for a moment as the confirmation.
    @objc private func copyCommitSHA(_ sender: NSButton) {
        let short = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        pasteboard.copy(short ? copySHA.short : copySHA.full)
        showCopyIcon(on: sender, copied: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + M.copiedFeedback) { [weak self, weak sender] in
            guard let self, let sender else { return }
            showCopyIcon(on: sender, copied: false)
        }
    }

    private func showCopyIcon(on button: NSButton, copied: Bool) {
        button.image = Self.copyIcon(copied: copied)
        button.toolTip = copied ? String(localized: "common.copied", defaultValue: "Copied", bundle: .module) : String(localized: "detail.meta.copySHAToolTip", defaultValue: "Copy the full SHA, with ⌥ the short one: \(copySHA.full)", bundle: .module)
    }

    /// Both states share the box and the alignment rect of the copy symbol, so the checkmark changes neither the button's size nor its baseline and nothing around it moves.
    private static func copyIcon(copied: Bool) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: Theme.monoSmall.pointSize, weight: .regular).applying(.init(paletteColors: [copied ? Theme.moss : Theme.inkMuted]))
        guard let copy = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return nil }
        guard copied, let check = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else {
            copy.accessibilityDescription = String(localized: "common.copySHA", defaultValue: "Copy SHA", bundle: .module)
            return copy
        }
        let box = copy.size
        let icon = NSImage(size: box, flipped: false) { rect in
            let size = check.size
            check.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
            return true
        }
        icon.alignmentRect = copy.alignmentRect
        icon.accessibilityDescription = String(localized: "common.copied", defaultValue: "Copied", bundle: .module)
        return icon
    }

    @objc private func openParent(_ sender: NSButton) {
        guard sender.tag < parentTargets.count else { return }
        onNavigate?(parentTargets[sender.tag])
    }
}

/// Catches a click on the message before its text view takes it; clicks on its scroller stay with the scroller.
@MainActor
final class ClickMonitor {
    var action: (() -> Void)? {
        didSet { update() }
    }
    private weak var view: NSScrollView?
    private var monitor: Any?

    init(view: NSScrollView) {
        self.view = view
    }

    /// Call when the view moves to another window.
    func update() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard view?.window != nil, action != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let view, event.window === view.window, let action else { return event }
            let clip = view.contentView
            guard clip.bounds.contains(clip.convert(event.locationInWindow, from: nil)) else { return event }
            action()
            return nil
        }
    }
}

/// The rounded line around the editable message while the pointer is over it; it stands outside the text, so the text keeps its place.
final class HoverOutline: NSView {
    private typealias H = Theme.Detail.MessageHover

    override init(frame: NSRect) {
        super.init(frame: frame)
        alphaValue = 0
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let inset = Theme.Stroke.hairline / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: H.radius, yRadius: H.radius)
        path.lineWidth = Theme.Stroke.hairline
        Theme.inkFaint.setStroke()
        path.stroke()
    }

    /// Every click goes through to the message.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
