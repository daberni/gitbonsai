import AppKit
import Hosting

/// The clone sheet's GitHub field: a text field with a list of the account's repositories floating under it while it has the focus.
/// Before typing it lists them all, most recently pushed first, typing narrows the list, ↑ ↓ move, ⏎ or a click picks and Esc closes. The pick shows in the field.
/// The list floats in a window of its own, so opening and narrowing it never moves the sheet.
@MainActor
final class RepositoryPicker: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private typealias M = Theme.Clone

    private enum Row {
        case loading
        case message(String)
        case repository(RemoteRepository)
    }

    let input = TextInput(placeholder: String(localized: "clone.search.placeholder", defaultValue: "Search your GitHub repositories", bundle: .module))
    let table = NSTableView()
    var onPick: ((RemoteRepository) -> Void)?
    /// The owner's picture by login, if it is in memory; a lookup that finishes posts `AvatarStore.didChange`.
    var ownerAvatar: ((String) -> NSImage?)?
    /// The list opened (true) or closed; while it is open ⏎ and Esc belong to it, not to the sheet's buttons.
    var onListShown: ((Bool) -> Void)?
    private(set) var picked: RemoteRepository?

    private let scroll = NSScrollView()
    private let panel: NSPanel
    private var repositories: [RemoteRepository]?
    private var failed = false
    private var rows: [Row] = []

    override init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        input.setAccessibilityIdentifier("clone.search")
        input.onChange = { [weak self] _ in
            guard let self else { return }
            // Typing after a pick searches again.
            if panel.isVisible { reload() } else { show() }
        }
        input.onCommand = { [weak self] command in self?.handle(command) ?? false }
        input.onFocusChange = { [weak self] focused in focused ? self?.show() : self?.hide() }

        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("repository")))
        table.setAccessibilityIdentifier("clone.search.results")
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.style = .plain
        table.rowHeight = M.pickerRowHeight
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false

        let background = PickerBackground()
        background.addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(avatarsChanged), name: AvatarStore.didChange, object: nil)
        panel.contentView = background
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true
        reload()
    }

    /// The account's repositories, newest push first; the list stops saying it loads.
    func show(_ repositories: [RemoteRepository]) {
        self.repositories = repositories
        reload()
    }

    func showFailure() {
        failed = true
        reload()
    }

    // MARK: List

    private var query: String { input.stringValue.trimmingCharacters(in: .whitespaces) }

    private func reload() {
        if failed {
            rows = [.message(String(localized: "clone.search.failed", defaultValue: "Your repositories couldn't be loaded. Enter the URL instead.", bundle: .module))]
        } else if let repositories {
            // A picked repository's name in the field shows the suggestions again, not just itself.
            let text = query == picked?.fullName ? "" : query
            let matches = RemoteRepository.search(repositories, for: text, limit: repositories.count)
            rows = matches.isEmpty ? [.message(repositories.isEmpty ? String(localized: "clone.search.none", defaultValue: "The account sees no repositories. An organisation may first have to allow GitBonsai.", bundle: .module) : String(localized: "welcome.list.noMatches", defaultValue: "No matches.", bundle: .module))] : matches.map(Row.repository)
        } else {
            rows = [.loading]
        }
        table.reloadData()
        if case .repository = rows.first {
            let index = rows.firstIndex { if case .repository(let repository) = $0 { repository == picked } else { false } } ?? 0
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        }
        if panel.isVisible { place() }
    }

    @objc private func avatarsChanged() {
        table.enumerateAvailableRowViews { rowView, _ in rowView.subviews.forEach { $0.needsDisplay = true } }
    }

    // MARK: Panel

    private func show() {
        guard let parent = input.window, !panel.isVisible else { return }
        reload()
        place()
        parent.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        onListShown?(true)
    }

    private func hide() {
        guard panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        onListShown?(false)
    }

    /// Under the field and as wide as it, tall enough for its rows up to `pickerRows`; it grows downwards from the field.
    private func place() {
        guard let window = input.window else { return }
        let field = window.convertToScreen(input.convert(input.bounds, to: nil))
        let height = CGFloat(min(rows.count, M.pickerRows)) * M.pickerRowHeight + 2 * M.pickerPadding
        panel.setFrame(CGRect(x: field.minX, y: field.minY - M.pickerGap - height, width: field.width, height: height), display: true)
        scroll.frame = panel.contentView?.bounds.insetBy(dx: M.pickerPadding, dy: M.pickerPadding) ?? .zero
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    // MARK: Keys

    private func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)):
            // While the list is closed ⏎ belongs to the sheet's default button.
            guard panel.isVisible || input.window == nil, table.selectedRow >= 0 else { return false }
            pick(row: table.selectedRow)
        case #selector(NSResponder.cancelOperation(_:)):
            guard panel.isVisible else { return false }
            hide()
        default: return false
        }
        return true
    }

    private func move(_ step: Int) {
        if !panel.isVisible { show() }
        guard case .repository = rows.first else { return }
        let row = min(max(table.selectedRow + step, 0), rows.count - 1)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func pick(row: Int) {
        guard rows.indices.contains(row), case .repository(let repository) = rows[row] else { return }
        picked = repository
        input.stringValue = repository.fullName
        hide()
        onPick?(repository)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .repository = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PanelSelectionRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view = RepositoryRowView()
        switch rows[row] {
        case .loading: view.content = .loading
        case .message(let text): view.content = .message(text)
        case .repository(let repository):
            view.content = .repository(repository)
            view.avatar = { [weak self] in self?.ownerAvatar?(repository.owner) }
        }
        view.onPress = { [weak self] in self?.pick(row: row) }
        return view
    }
}

/// The list's surface: the field's background with a hairline, like the ref picker's dropdown.
private final class PickerBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let inset = Theme.Stroke.hairline / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: Theme.Control.radius, yRadius: Theme.Control.radius)
        Theme.surface2.setFill()
        path.fill()
        Theme.hairline.setStroke()
        path.lineWidth = Theme.Stroke.hairline
        path.stroke()
    }
}

/// One line of the repository list: the owner's picture, owner muted, name strong, a lock for a private repository, the description muted after it.
private final class RepositoryRowView: NSView {
    enum Content {
        case loading
        case message(String)
        case repository(RemoteRepository)
    }

    var content: Content? {
        didSet {
            needsDisplay = true
            if case .loading = content { showSpinner() }
        }
    }
    var avatar: (() -> NSImage?)?
    var onPress: (() -> Void)?
    private var spinner: NSProgressIndicator?

    private func showSpinner() {
        guard spinner == nil else { return }
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.RefPicker.rowPadding + (Theme.Clone.pickerAvatar - Theme.Icon.regular) / 2),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: Theme.Icon.regular),
            spinner.heightAnchor.constraint(equalToConstant: Theme.Icon.regular),
        ])
        spinner.startAnimation(nil)
        self.spinner = spinner
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let content, let context = NSGraphicsContext.current?.cgContext else { return }
        let left = Theme.RefPicker.rowPadding
        let right = bounds.width - Theme.RefPicker.rowPadding
        let textLeft = left + Theme.Clone.pickerAvatar + Theme.RefPicker.glyphGap
        switch content {
        case .loading:
            let message = NSAttributedString(string: String(localized: "clone.search.loading", defaultValue: "Loading your repositories…", bundle: .module), attributes: [.font: Theme.body, .foregroundColor: Theme.inkMuted, .paragraphStyle: RefPickerRowView.truncating])
            RefPickerRowView.draw(message, x: textLeft, width: right - textLeft, midY: bounds.midY)
        case .message(let text):
            let message = NSAttributedString(string: text, attributes: [.font: Theme.body, .foregroundColor: Theme.inkMuted, .paragraphStyle: RefPickerRowView.truncating])
            RefPickerRowView.draw(message, x: left, width: right - left, midY: bounds.midY)
        case .repository(let repository):
            let title = NSMutableAttributedString(string: "\(repository.owner)/", attributes: [.font: Theme.body, .foregroundColor: Theme.inkMuted])
            title.append(NSAttributedString(string: repository.name, attributes: [.font: Theme.bodyStrong, .foregroundColor: Theme.ink]))
            title.addAttribute(.paragraphStyle, value: RefPickerRowView.truncating, range: NSRange(location: 0, length: title.length))
            let size = Theme.Clone.pickerAvatar
            let circle = CGRect(x: left, y: bounds.midY - size / 2, width: size, height: size)
            if let image = avatar?() {
                AvatarDrawing.draw(image, in: circle, ring: 0, context: context)
            } else {
                context.setFillColor(Theme.hairline.cgColor)
                context.fillEllipse(in: circle.insetBy(dx: Theme.Avatar.ringGap, dy: Theme.Avatar.ringGap))
            }
            var x = textLeft
            let titleWidth = min(ceil(title.size().width), right - x)
            RefPickerRowView.draw(title, x: x, width: titleWidth, midY: bounds.midY)
            x += titleWidth + Theme.RefPicker.detailGap
            if repository.isPrivate, x + Theme.Icon.small < right {
                NSImage.lock.draw(in: CGRect(x: x, y: bounds.midY - Theme.Icon.small / 2, width: Theme.Icon.small, height: Theme.Icon.small), tint: Theme.inkMuted, context: context)
                x += Theme.Icon.small + Theme.RefPicker.detailGap
            }
            if let summary = repository.summary, x < right {
                let detail = NSAttributedString(string: summary, attributes: [.font: Theme.caption, .foregroundColor: Theme.inkMuted, .paragraphStyle: RefPickerRowView.truncating])
                RefPickerRowView.draw(detail, x: x, width: right - x, midY: bounds.midY)
            }
        }
    }
}
