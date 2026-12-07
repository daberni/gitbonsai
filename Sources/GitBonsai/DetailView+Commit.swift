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
        let subject = SubjectLabel(wrappingLabelWithString: commit.subject)
        subject.font = Theme.title
        subject.textColor = Theme.ink
        // Selectable and copyable like the body below it.
        subject.isSelectable = true
        subject.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if access == .allowed {
            subject.onDoubleClick = { [weak self] in self?.onEditMessage?() }
            subject.toolTip = String(localized: "detail.commit.subjectToolTip", defaultValue: "Double-click to edit the message (\(CommandShortcut.editMessage.display))", bundle: .module)
        }
        let subjectLine = access.map { subjectRow(subject, edit: editButton(access: $0)) } ?? subject
        add(subjectLine)
        subjectLabel = subject
        var messageViews: [NSView] = [subjectLine]
        // Trailers read as data, not prose: co-authors join the people below, the rest form a key/value block.
        let body = CommitTrailer.body(commit.body, without: commit.trailers).trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty {
            let bodyLabel = MessageBodyView(body)
            add(bodyLabel)
            messageViews.append(bodyLabel)
        }
        let otherTrailers = commit.trailers.filter { !$0.isCoAuthor }
        if !otherTrailers.isEmpty {
            let block = trailerBlock(otherTrailers)
            add(block, fill: false)
            messageViews.append(block)
        }
        message = (commit.id, messageViews)

        // Author and committer appear separately as soon as anything differs; otherwise one line says both.
        let samePerson = commit.authorName == commit.committerName && commit.authorEmail == commit.committerEmail
        let sameTime = abs(commit.authorDate.timeIntervalSince(commit.committerDate)) < 1
        if samePerson && sameTime {
            add(person(commit.authorName, role: String(localized: "detail.commit.authoredAndCommitted", defaultValue: "Authored and committed", bundle: .module, comment: "Detail panel: role of the one person who wrote and committed a commit, followed by the date"), date: commit.authorDate, ring: strand, avatar: AvatarView.Source(email: commit.authorEmail, commit: commit.id, repository: repository, store: avatars)))
        } else {
            add(person(commit.authorName, role: String(localized: "detail.commit.authored", defaultValue: "Authored", bundle: .module, comment: "Detail panel: role of the commit's author, followed by the date"), date: commit.authorDate, ring: strand, avatar: AvatarView.Source(email: commit.authorEmail, commit: commit.id, repository: repository, store: avatars)))
            add(person(commit.committerName, role: String(localized: "detail.commit.committed", defaultValue: "Committed", bundle: .module, comment: "Detail panel: role of the commit's committer, followed by the date"), date: commit.committerDate, ring: Theme.hairline, avatar: AvatarView.Source(email: commit.committerEmail, commit: commit.id, repository: repository, store: avatars)))
        }
        for coAuthor in commit.coAuthors {
            let identity = coAuthor.person
            add(person(identity.name, role: String(localized: "detail.commit.coAuthored", defaultValue: "Co-Author", bundle: .module, comment: "Detail panel: role of a person named in a Co-authored-by trailer"), date: nil, ring: Theme.hairline, avatar: AvatarView.Source(email: identity.email, commit: commit.id, repository: repository, store: avatars)))
        }
        addPullRequests(of: commit.id)

        add(divider())

        let section = files.commitSection(for: commit.id, replacing: previous)
        add(section.header)
        add(section.list)
        if previous?.commitID != commit.id { scroll(.zero) }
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

    /// `date` is nil for a co-author, whose trailer has none.
    private func person(_ name: String, role: String, date: Date?, ring: NSColor, avatar source: AvatarView.Source) -> NSView {
        let avatar = AvatarView(initials: GraphRowView.initials(name), ring: ring, source: source)
        let nameLabel = label(name, font: Theme.body, color: Theme.ink)
        let detail = label(date.map { "\(role) · \(DateText.relative($0))" } ?? role, font: Theme.caption, color: Theme.inkMuted)
        detail.toolTip = date.map(DateText.exact)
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

/// The subject of the shown commit, selectable like the body; a double click asks to edit the message.
/// Once a click made the field selectable, later clicks go to the window's field editor, so the double click is caught before it reaches it.
private final class SubjectLabel: NSTextField {
    var onDoubleClick: (() -> Void)? {
        didSet { updateMonitor() }
    }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateMonitor()
    }

    private func updateMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil, onDoubleClick != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.clickCount == 2, event.window === window, let onDoubleClick else { return event }
            guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return event }
            onDoubleClick()
            return nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2, let onDoubleClick else { return super.mouseDown(with: event) }
        onDoubleClick()
    }
}
