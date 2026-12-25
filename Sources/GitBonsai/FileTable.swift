import GitBonsaiCore
import AppKit
import GitEngine

/// The table under `FileListView`: clicks, arrows and menus go to the list's own rules, Space to staging, everything else (type-select, focus) is the table's.
/// In tree layout the outline view indents the folders and draws their disclosure triangles; ← and → close and open the folder at the list's cursor.
final class FileTable: NSOutlineView {
    /// The `files.load` interval of the rows handed over last, ended by the next draw.
    var loading: Signposts.Interval?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        loading?.end()
        loading = nil
    }

    weak var list: FileListView?

    /// The file list of `window` has the focus; the staging keys then act on its selected files.
    @MainActor
    static func isFocused(in window: NSWindow?) -> Bool { window?.firstResponder is FileTable }

    override var acceptsFirstResponder: Bool { list?.takesFocus ?? false }

    /// Like a Finder list, a click into an inactive window already chooses the file.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A click on a file or folder acts on release, on a hovered action button, a folder's disclosure triangle or by the list's selection rules; headers keep the table's handling for their links.
    override func mouseDown(with event: NSEvent) {
        guard let list else { return }
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        // Headers keep the table's handling for their links, disclosure triangles the outline's.
        guard list.isItem(atTableRow: row), !frameOfOutlineCell(atRow: row).contains(point) else { return super.mouseDown(with: event) }
        window?.makeFirstResponder(self)
        // The selection changes on release, so a press that leaves the row does nothing, as before.
        var up: NSEvent?
        while up == nil, let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp { up = next }
        }
        guard let up, self.row(at: convert(up.locationInWindow, from: nil)) == row else { return }
        let cell = view(atColumn: 0, row: row, makeIfNecessary: false)
        if let cell = cell as? FileListRow, let action = cell.action(at: cell.convert(up.locationInWindow, from: nil)) {
            list.perform(action, atTableRow: row)
        } else {
            list.click(atTableRow: row, flags: event.modifierFlags)
        }
    }

    /// Section headers and every row of the flat layout span the whole width; the outline view would keep room for disclosure triangles in front of them.
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        guard let list, list.fileLayout == .flat || list.isHeader(atTableRow: row) else { return super.frameOfCell(atColumn: column, row: row) }
        return rect(ofRow: row)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return list?.menu(atTableRow: row)
    }

    override func keyDown(with event: NSEvent) {
        // Space, the primary action on a selection as Quick Look is in Finder, stages or unstages; letters stay with type-select.
        if event.charactersIgnoringModifiers == " ", event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            list?.onToggle?()
            return
        }
        let extending = event.modifierFlags.contains(.shift)
        switch event.specialKey {
        case .upArrow?: list?.moveSelection(by: -1, extending: extending)
        case .downArrow?: list?.moveSelection(by: 1, extending: extending)
        // Not the outline's own ← and →: they would act on every selected row, and a selected folder selects its files too.
        case .leftArrow?: _ = list?.expandOrCollapse(false)
        case .rightArrow?: _ = list?.expandOrCollapse(true)
        default: super.keyDown(with: event)
        }
    }
}

/// A section's caption in capitals with its action links on the right, at the bottom of its row; the room above it is the gap to the previous section.
final class FileSectionHeaderView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("fileSection")
    static let linksPerSection = 4
    private let title = NSTextField(labelWithString: "")
    private let links = NSStackView()

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        links.orientation = .horizontal
        links.spacing = Theme.Space.m
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [title, links] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor),
            title.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -Theme.FileList.sectionHeight / 2),
            title.trailingAnchor.constraint(lessThanOrEqualTo: links.leadingAnchor, constant: -Theme.Space.xs),
            links.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.xs),
            links.centerYAnchor.constraint(equalTo: title.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ section: FileListView.Section, tag: Int, target: AnyObject, action: Selector) {
        let text = section.isName ? section.title : section.title.uppercased(with: AppLanguage.locale)
        let truncating = NSMutableParagraphStyle()
        truncating.lineBreakMode = .byTruncatingTail
        title.attributedStringValue = NSAttributedString(string: text, attributes: [.font: section.isName ? Theme.monoSmall : Theme.label, .foregroundColor: Theme.inkMuted, .kern: section.isName ? 0 : Theme.labelKern, .paragraphStyle: truncating])
        title.toolTip = section.toolTip
        links.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, link) in section.actions.prefix(Self.linksPerSection).enumerated() {
            let button = LinkButton(target: target, action: action)
            button.attributedTitle = NSAttributedString(string: link.title, attributes: [.font: Theme.caption, .foregroundColor: link.isDestructive ? Theme.persimmon : Theme.moss])
            button.tag = tag * Self.linksPerSection + index
            links.addArrangedSubview(button)
        }
    }
}
