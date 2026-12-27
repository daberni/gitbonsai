import GitBonsaiCore
import System
import AppKit

/// The list of the empty tab, in columns: section headings, repository rows with branch, open mark and star, and the hints of empty sections.
/// It draws every row itself; the favourites sit in a `WelcomeFavoritesTable` so they reorder with AppKit's drag. The search field above it moves the selection.
final class WelcomeListView: NSView {
    /// A new list keeps the selected repository when it is still listed, so a background refresh does not move the selection.
    var list = WelcomeList(favorites: [], recents: [], folders: [], openPaths: [], filter: "", recentLimit: 0) {
        didSet {
            layoutItems()
            let selectedPath = selection.flatMap { oldValue.entries.indices.contains($0) ? oldValue.entries[$0].path : nil }
            let entries = list.entries
            selection = entries.firstIndex { $0.path == selectedPath } ?? (entries.isEmpty ? nil : 0)
        }
    }
    /// No repository folder is configured, so the last column offers the settings.
    var showsFolderHint = false {
        didSet {
            settingsLink.isHidden = !showsFolderHint
            layoutItems()
        }
    }
    /// Space before the first column; the columns scroll through it to the edge.
    var leadingInset: CGFloat = 0 { didSet { if leadingInset != oldValue { layoutItems() } } }
    var onOpen: ((_ path: FilePath, _ background: Bool) -> Void)?
    var onToggleFavorite: ((FilePath) -> Void)?
    /// A favourite dragged to a new place among the favourites: the path and its index in the list without it.
    var onMoveFavorite: ((FilePath, Int) -> Void)?
    /// While the folders are scanned for the first time an empty folder column says so instead of "No repositories found."
    var isScanning = false { didSet { if isScanning != oldValue { needsDisplay = true } } }
    /// While a favourite is dragged no row is hovered: the rows move under a still pointer.
    private var isDragging = false
    private lazy var favoritesTable = WelcomeFavoritesTable(list: self)
    var onOpenSettings: (() -> Void)?

    private(set) var selection: Int? { didSet { if selection != oldValue { redraw() } } }
    private var hovered: Int? { didSet { if hovered != oldValue { redraw() } } }
    private lazy var pointer: ListHover = {
        let hover = ListHover(view: self)
        hover.onChange = { [weak self] point in
            guard let self, !isDragging else { return }
            hovered = point.flatMap { self.entry(at: $0) }
        }
        return hover
    }()
    private let settingsLink = NSButton(title: "", target: nil, action: nil)

    private typealias M = Theme.Welcome

    private enum Item {
        case caption(String)
        case entry(Int)
        case message(String)
    }

    private var items: [(item: Item, frame: CGRect)] = []

    /// The width all columns take side by side.
    static func width(columns: Int) -> CGFloat {
        CGFloat(columns) * M.columnWidth + CGFloat(max(columns - 1, 0)) * M.columnGap
    }

    /// The columns behind their inset and a trailing margin, at least the visible width: wider only when the columns overflow it.
    var documentWidth: CGFloat {
        max(leadingInset + Self.width(columns: list.columns.count) + M.sideMargin, superview?.bounds.width ?? 0)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        settingsLink.isBordered = false
        settingsLink.attributedTitle = NSAttributedString(string: String(localized: "welcome.list.chooseFolders", defaultValue: "Choose repository folders in Settings…", bundle: .module), attributes: [.font: Theme.body, .foregroundColor: Theme.moss])
        settingsLink.target = self
        settingsLink.action = #selector(openSettings(_:))
        settingsLink.isHidden = true
        addSubview(settingsLink)
        addSubview(favoritesTable)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    // MARK: Layout

    private func layoutItems() {
        items = []
        var entryIndex = 0
        var bottom: CGFloat = 0
        for (column, sections) in list.columns.enumerated() {
            let x = leadingInset + CGFloat(column) * (M.columnWidth + M.columnGap)
            var y: CGFloat = 0
            func add(_ item: Item, height: CGFloat) {
                items.append((item, CGRect(x: x, y: y, width: M.columnWidth, height: height)))
                y += height
            }
            for section in sections {
                add(.caption(section.title), height: M.captionHeight)
                y += M.captionGap
                if section.entries.isEmpty { add(.message(emptyText(section)), height: M.messageHeight) }
                for _ in section.entries {
                    add(.entry(entryIndex), height: M.rowHeight)
                    entryIndex += 1
                }
                y += M.sectionGap
            }
            if showsFolderHint, column == list.columns.count - 1 {
                add(.message(String(localized: "welcome.list.suggestFolders", defaultValue: "Also suggest repositories from your own folders:", bundle: .module)), height: M.messageHeight)
                settingsLink.sizeToFit()
                settingsLink.setFrameOrigin(CGPoint(x: x + M.textInset, y: y))
                y += M.messageHeight
            }
            bottom = max(bottom, y)
        }
        let favorites = (0..<favoriteCount).compactMap { frame(ofEntry: $0) }
        if let first = favorites.first, let last = favorites.last {
            let tableFrame = CGRect(x: first.minX - WelcomeFavoritesTable.handleMargin, y: first.minY, width: first.width + WelcomeFavoritesTable.handleMargin, height: last.maxY - first.minY)
            favoritesTable.tableColumns.first?.width = tableFrame.width
            favoritesTable.frame = tableFrame
        }
        favoritesTable.isHidden = favorites.isEmpty
        favoritesTable.count = favorites.count
        let size = NSSize(width: documentWidth, height: max(bottom, superview?.bounds.height ?? 0))
        if frame.size != size { setFrameSize(size) }
        needsDisplay = true
    }

    private func emptyText(_ section: WelcomeList.Section) -> String {
        if list.isFiltered { return String(localized: "welcome.list.noMatches", defaultValue: "No matches.", bundle: .module) }
        if section.kind == .folder, isScanning { return String(localized: "welcome.list.scanning", defaultValue: "Looking for repositories…", bundle: .module, comment: "A folder column of the welcome page while its first scan runs.") }
        return section.kind == .recents ? String(localized: "welcome.list.noRecents", defaultValue: "Nothing opened yet. You can also drop a folder on the window.", bundle: .module) : String(localized: "welcome.list.noRepositories", defaultValue: "No repositories found.", bundle: .module)
    }

    private func frame(ofEntry index: Int) -> CGRect? {
        items.first { if case .entry(index) = $0.item { true } else { false } }?.frame
    }

    /// The favourite's drag handle, in the margin before the row so favourites line up with Recent.
    private func handleBox(in frame: CGRect) -> CGRect {
        let width = M.handleDot + M.handleSpacing
        let height = M.handleDot + 2 * M.handleSpacing
        return CGRect(x: frame.minX - Theme.Space.xs - width, y: frame.midY - height / 2, width: width, height: height)
    }

    /// Redraws this view and the favourites table, which draws its rows through `drawEntry`.
    private func redraw() {
        needsDisplay = true
        favoritesTable.enumerateAvailableRowViews { rowView, _ in rowView.subviews.forEach { $0.needsDisplay = true } }
    }

    private func starBox(in frame: CGRect) -> CGRect {
        CGRect(x: frame.maxX - M.textInset - Theme.Icon.small, y: frame.midY - Theme.Icon.small / 2, width: Theme.Icon.small, height: Theme.Icon.small)
    }

    // MARK: Selection

    /// Moves the selection by `step` rows and keeps it in view.
    func moveSelection(by step: Int) {
        let count = list.entries.count
        guard count > 0 else { return }
        selection = min(max((selection ?? -1) + step, 0), count - 1)
        if let selection, let frame = frame(ofEntry: selection) {
            // The heading above the first rows of a column comes along, so the section's name stays readable.
            let top = frame.minY <= M.captionHeight + M.captionGap + M.rowHeight ? CGRect(x: frame.minX, y: 0, width: frame.width, height: 1) : frame
            scrollToVisible(frame.union(top).insetBy(dx: 0, dy: -M.captionHeight / 2))
        }
    }

    func openSelection(background: Bool) {
        guard let selection, list.entries.indices.contains(selection) else { return }
        onOpen?(list.entries[selection].path, background)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let entries = list.entries
        for (item, frame) in items where frame.intersects(dirtyRect) {
            switch item {
            case .caption(let title):
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byTruncatingMiddle
                let text = NSAttributedString(string: title.uppercased(with: AppLanguage.locale), attributes: [.font: Theme.label, .foregroundColor: Theme.inkMuted, .kern: Theme.labelKern, .paragraphStyle: paragraph])
                let height = ceil(text.size().height)
                text.draw(in: CGRect(x: frame.minX + M.textInset, y: frame.maxY - M.captionBaseline - height, width: frame.width - 2 * M.textInset, height: height))
            case .message(let text):
                NSAttributedString(string: text, attributes: [.font: Theme.body, .foregroundColor: Theme.inkMuted]).draw(in: CGRect(x: frame.minX + M.textInset, y: frame.minY + M.messageTextOffset, width: frame.width - 2 * M.textInset, height: frame.height))
            case .entry(let index):
                // The favourites table draws its own rows.
                guard index >= favoriteCount else { continue }
                draw(entries[index], index: index, in: frame, plain: false, context: context)
            }
        }
    }

    /// Draws one repository row into `frame` of the current context; `plain` leaves out selection and hover, as for the drag image.
    func drawEntry(_ index: Int, in frame: CGRect, plain: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext, list.entries.indices.contains(index) else { return }
        draw(list.entries[index], index: index, in: frame, plain: plain, context: context)
    }

    private func draw(_ entry: WelcomeList.Entry, index: Int, in frame: CGRect, plain: Bool, context: CGContext) {
        let hovered = plain ? nil : hovered
        if !plain, selection == index {
            Theme.surfaceSelected.setFill()
            NSBezierPath(roundedRect: frame, xRadius: M.rowRadius, yRadius: M.rowRadius).fill()
        } else if hovered == index {
            Theme.ink.withAlphaComponent(Theme.Wash.hover).setFill()
            NSBezierPath(roundedRect: frame, xRadius: M.rowRadius, yRadius: M.rowRadius).fill()
        }
        var textX = frame.minX + M.textInset
        if index < favoriteCount {
            // Two columns of dots say the favourite can be dragged into another place.
            let origin = handleBox(in: frame).origin
            context.setFillColor((hovered == index ? Theme.inkMuted : Theme.inkFaint).cgColor)
            for column in 0..<2 {
                for row in 0..<3 {
                    context.fillEllipse(in: CGRect(x: origin.x + CGFloat(column) * M.handleSpacing, y: origin.y + CGFloat(row) * M.handleSpacing, width: M.handleDot, height: M.handleDot))
                }
            }
        }
        if entry.isWorktree {
            textX += M.worktreeIndent
            NSImage.bonsaiLinked.draw(in: CGRect(x: textX - M.worktreeGlyph - Theme.Space.xs, y: frame.minY + M.nameLine.top, width: M.worktreeGlyph, height: M.worktreeGlyph), tint: Theme.inkMuted, context: context)
        }
        // The star shows on pinned rows and, as the way to pin, under the pointer.
        let star = starBox(in: frame)
        if entry.isFavorite || hovered == index {
            (entry.isFavorite ? NSImage.starFill : NSImage.star).draw(in: star, tint: entry.isFavorite ? Theme.moss : Theme.inkFaint, context: context)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let trailing = NSMutableParagraphStyle()
        trailing.alignment = .right
        trailing.lineBreakMode = .byTruncatingTail
        let rightEdge = star.minX - Theme.Space.s
        let sideWidth = M.sideColumn
        let textWidth = rightEdge - sideWidth - Theme.Space.s - textX
        NSAttributedString(string: entry.name, attributes: [.font: Theme.bodyStrong, .foregroundColor: Theme.ink, .paragraphStyle: paragraph]).draw(in: CGRect(x: textX, y: frame.minY + M.nameLine.top, width: textWidth, height: M.nameLine.height))
        NSAttributedString(string: entry.detail, attributes: [.font: Theme.caption, .foregroundColor: Theme.inkMuted, .paragraphStyle: paragraph]).draw(in: CGRect(x: textX, y: frame.minY + M.folderLine.top, width: textWidth, height: M.folderLine.height))
        if let branch = entry.branch {
            let text = NSAttributedString(string: branch, attributes: [.font: Theme.caption, .foregroundColor: Theme.inkMuted, .paragraphStyle: trailing])
            let width = min(ceil(text.size().width), sideWidth - Theme.Icon.small - Theme.Space.xs)
            text.draw(in: CGRect(x: rightEdge - width, y: frame.minY + M.nameLine.top + M.branchShift, width: width, height: M.folderLine.height))
            NSImage.branch.draw(in: CGRect(x: rightEdge - width - Theme.Space.xs - Theme.Icon.small, y: frame.minY + M.nameLine.top + M.branchShift, width: Theme.Icon.small, height: Theme.Icon.small), tint: Theme.inkFaint, context: context)
        }
        if entry.isOpen {
            NSAttributedString(string: String(localized: "welcome.list.opened", defaultValue: "Opened", bundle: .module, comment: "Badge on a welcome page entry whose repository is open in a tab."), attributes: [.font: Theme.pillStrong, .foregroundColor: Theme.moss, .paragraphStyle: trailing]).draw(in: CGRect(x: rightEdge - sideWidth, y: frame.minY + M.folderLine.top, width: sideWidth, height: M.folderLine.height))
        }
    }

    // MARK: Mouse

    /// The hover follows the pointer, also while the list scrolls under a still pointer.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pointer.attach()
    }

    private func entry(at point: CGPoint) -> Int? {
        for (item, frame) in items {
            guard case .entry(let index) = item else { continue }
            let handleMargin = index < favoriteCount ? WelcomeFavoritesTable.handleMargin : 0
            if frame.contains(point) || CGRect(x: frame.minX - handleMargin, y: frame.minY, width: handleMargin, height: frame.height).contains(point) { return index }
        }
        return nil
    }

    private func isOnStar(_ point: CGPoint, of index: Int) -> Bool {
        guard let frame = frame(ofEntry: index) else { return false }
        return starBox(in: frame).insetBy(dx: -Theme.Space.xs, dy: -Theme.Space.xs).contains(point)
    }

    override func mouseDown(with event: NSEvent) {
        guard let index = entry(at: convert(event.locationInWindow, from: nil)) else { return }
        selection = index
    }

    /// The favourites in the list: the first entries, while no search narrows them.
    private var favoriteCount: Int {
        guard list.isUnfiltered else { return 0 }
        return list.sections.first { $0.kind == .favorites }?.entries.count ?? 0
    }

    /// A click opens the repository, ⌘-click opens it in the background like ⌘⏎, and a click on the star pins or unpins it.
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = entry(at: point), index == selection else { return }
        activate(index, at: point, event: event)
    }

    /// A click on a favourite, which the table reports once it knows the press was no drag.
    func press(favorite index: Int, event: NSEvent) {
        selection = index
        activate(index, at: convert(event.locationInWindow, from: nil), event: event)
    }

    private func activate(_ index: Int, at point: CGPoint, event: NSEvent) {
        let path = list.entries[index].path
        if isOnStar(point, of: index) { onToggleFavorite?(path) } else { onOpen?(path, event.modifierFlags.contains(.command)) }
    }

    func favoriteDragBegan() {
        isDragging = true
        hovered = nil
    }

    func favoriteDragEnded() {
        isDragging = false
        if let window { hovered = entry(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    func moveFavorite(from source: Int, to target: Int) {
        guard source < favoriteCount else { return }
        onMoveFavorite?(list.entries[source].path, target)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let index = entry(at: convert(event.locationInWindow, from: nil)) else { return nil }
        selection = index
        let entry = list.entries[index]
        let menu = NSMenu()
        let open = NSMenuItem(title: String(localized: "welcome.menu.open", defaultValue: "Open", bundle: .module, comment: "Context menu item of a welcome page entry."), action: #selector(openFromMenu(_:)), keyEquivalent: "")
        let background = NSMenuItem(title: String(localized: "welcome.menu.openInBackground", defaultValue: "Open in background Tab", bundle: .module), action: #selector(openInBackgroundFromMenu(_:)), keyEquivalent: "")
        let favorite = NSMenuItem(title: entry.isFavorite ? String(localized: "welcome.menu.unpin", defaultValue: "Remove from Favourites", bundle: .module) : String(localized: "welcome.menu.pin", defaultValue: "Add to Favourites", bundle: .module), action: #selector(toggleFavoriteFromMenu(_:)), keyEquivalent: "")
        for item in [open, background, favorite] {
            item.target = self
            item.representedObject = entry.path.string
            menu.addItem(item)
        }
        menu.insertItem(.separator(), at: 2)
        return menu
    }

    @objc private func openFromMenu(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        onOpen?(FilePath(path), false)
    }

    @objc private func openInBackgroundFromMenu(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        onOpen?(FilePath(path), true)
    }

    @objc private func toggleFavoriteFromMenu(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        onToggleFavorite?(FilePath(path))
    }

    @objc private func openSettings(_ sender: Any?) {
        onOpenSettings?()
    }
}
