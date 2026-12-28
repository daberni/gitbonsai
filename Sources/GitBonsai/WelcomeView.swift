import GitBonsaiCore
import System
import AppKit

/// What a tab shows before it has a repository: the ways to create, open or clone one, and a search over the pinned, recently used and discovered repositories in columns.
final class WelcomeView: NSView, NSSearchFieldDelegate {
    var recents: [FilePath] = [] { didSet { if recents != oldValue { rebuild() } } }
    /// Repositories already open in a tab; their rows are marked.
    var openPaths: Set<FilePath> = [] { didSet { if openPaths != oldValue { rebuild() } } }
    var onOpenPath: ((_ path: FilePath, _ background: Bool) -> Void)?
    var onChooseFolder: (() -> Void)?
    var onClone: (() -> Void)?
    var onNewRepository: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    private let searchField = NSSearchField()
    var preferredFirstResponder: NSView { searchField }
    private let listView = WelcomeListView()
    private typealias M = Theme.Welcome
    private let openButton = NSButton(title: String(localized: "welcome.open", defaultValue: "Open Folder…", bundle: .module), target: nil, action: nil)
    private let newButton = NSButton(title: String(localized: "welcome.new", defaultValue: "New Repository…", bundle: .module), target: nil, action: nil)
    private let cloneButton = NSButton(title: String(localized: "welcome.clone", defaultValue: "Clone…", bundle: .module), target: nil, action: nil)
    private let scrollView = NSScrollView()
    private let discovery: RepositoryDiscoveryStore
    private let settings: AppSettings
    private let observers = NotificationObservers()

    init(settings: AppSettings, discovery: RepositoryDiscoveryStore) {
        self.settings = settings
        self.discovery = discovery
        super.init(frame: .zero)
        searchField.placeholderString = String(localized: "welcome.search.placeholder", defaultValue: "Search repositories", bundle: .module)
        searchField.controlSize = .large
        searchField.delegate = self
        for (button, glyph, action) in [(newButton, NSImage.folderNew, #selector(newRepository(_:))), (openButton, NSImage.folder, #selector(chooseFolder(_:))), (cloneButton, NSImage.arrowDownCircle, #selector(clone(_:)))] {
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.image = glyph.sized(Theme.Icon.small)
            button.imagePosition = .imageLeading
            button.target = self
            button.action = action
        }
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        listView.onOpen = { [weak self] path, background in self?.onOpenPath?(path, background) }
        listView.onToggleFavorite = { [weak self] path in self?.settings.toggleFavorite(path) }
        listView.onMoveFavorite = { [weak self] path, index in self?.settings.moveFavorite(path, to: index) }
        listView.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        observers.observe(RepositoryDiscoveryStore.didChange) { [weak self] in self?.rebuild() }
        observers.observe(AppSettings.didChange, object: settings) { [weak self] in self?.rebuild() }
        // A vertical scroller that comes or goes with the list's height narrows or widens the visible width without a layout of this view; the columns are fitted to it again.
        scrollView.contentView.postsFrameChangedNotifications = true
        observers.observe(NSView.frameDidChangeNotification, object: scrollView.contentView) { [weak self] in self?.needsLayout = true }

        scrollView.documentView = listView
        for view in [searchField, newButton, openButton, cloneButton, scrollView] as [NSView] { addSubview(view) }

        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    /// Shows the cached result at once and scans the folders again in the background.
    func refresh() {
        rebuild()
        discovery.refresh()
    }

    private func rebuild() {
        let configured = Set(settings.repositoryFolders)
        // Every configured folder gets its column at once; repositories fill in when a scan delivers them.
        let folders = settings.repositoryFolders.map { path in discovery.folders.first { $0.path == path } ?? RepositoryDiscoveryStore.Folder(path: path, repositories: []) }
        listView.isScanning = !discovery.hasScanned
        listView.showsFolderHint = configured.isEmpty
        let columnCount = listView.list.columns.count
        listView.list = WelcomeList(favorites: settings.favoriteRepositories, recents: recents, folders: folders, openPaths: openPaths, filter: searchField.stringValue, recentLimit: M.maximumRows)
        if listView.list.columns.count != columnCount { needsLayout = true }
    }

    // MARK: Layout

    /// The title, the actions and the search keep a reading width in the middle.
    private var headerWidth: CGFloat { min(M.headerWidth, bounds.width - 2 * Theme.Space.xl) }
    private var headerX: CGFloat { (bounds.width - headerWidth) / 2 }

    override func layout() {
        super.layout()
        let x = headerX
        let width = headerWidth
        var buttonX = x + width
        for button in [cloneButton, openButton, newButton] {
            button.sizeToFit()
            buttonX -= button.frame.width
            button.frame = CGRect(x: buttonX, y: M.top + (M.mark - M.searchHeight) / 2, width: button.frame.width, height: M.searchHeight)
            buttonX -= Theme.Space.s
        }
        searchField.frame = CGRect(x: x, y: M.top + M.mark + M.searchGap, width: width, height: M.searchHeight)
        let listTop = searchField.frame.maxY + M.listGap
        // The list spans the whole width so its columns scroll to the edges; they sit centred while they fit, else behind a margin.
        scrollView.frame = CGRect(x: 0, y: listTop, width: bounds.width, height: max(bounds.height - listTop, 0))
        // Centred under the header, measured against the whole width; a vertical scroller narrows only the visible width, so the columns stay clear of it.
        let columnsWidth = WelcomeListView.width(columns: listView.list.columns.count)
        let visibleWidth = scrollView.contentSize.width
        let fits = columnsWidth + 2 * M.sideMargin <= visibleWidth
        listView.leadingInset = fits ? min((bounds.width - columnsWidth) / 2, visibleWidth - columnsWidth - M.sideMargin) : M.sideMargin
        listView.setFrameSize(NSSize(width: listView.documentWidth, height: listView.frame.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        Theme.surface0.setFill()
        bounds.fill()
        let x = headerX
        NSImage.bonsaiMain.draw(in: CGRect(x: x + M.textInset, y: M.top, width: M.mark, height: M.mark), tint: Theme.moss, context: context)
        let title = NSAttributedString(string: String(localized: "welcome.title", defaultValue: "Open Repository", bundle: .module, comment: "Heading of the welcome page."), attributes: [.font: Theme.heading, .foregroundColor: Theme.ink])
        title.draw(at: CGPoint(x: x + M.textInset + M.mark + Theme.Space.m, y: M.top + (M.mark - title.size().height) / 2))
    }

    // MARK: Keys

    func controlTextDidChange(_ notification: Notification) {
        rebuild()
    }

    /// The arrow keys move through the list while the search field keeps the focus; ⏎ opens the selection, Esc clears the search.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): listView.moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)): listView.moveSelection(by: -1)
        case #selector(NSResponder.insertNewline(_:)): listView.openSelection(background: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
        case #selector(NSResponder.cancelOperation(_:)):
            searchField.stringValue = ""
            rebuild()
        default: return false
        }
        return true
    }

    /// ⌘⏎ reaches the window as a key equivalent before the search field sees it, and opens the selection in the background.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isReturn = event.keyCode == KeyCode.return || event.keyCode == KeyCode.keypadEnter
        guard isReturn, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, window?.firstResponder === searchField.currentEditor() else { return super.performKeyEquivalent(with: event) }
        listView.openSelection(background: true)
        return true
    }

    @objc private func chooseFolder(_ sender: Any?) {
        onChooseFolder?()
    }

    @objc private func newRepository(_ sender: Any?) {
        onNewRepository?()
    }

    @objc private func clone(_ sender: Any?) {
        onClone?()
    }
}

/// Hosts the active tab's content and accepts a folder dropped anywhere on it.
final class TabContentView: ContainerView {
    var onDropFolders: (([FilePath]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    private func folders(in sender: NSDraggingInfo) -> [String] {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter(\.hasDirectoryPath).map(\.path)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        folders(in: sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let paths = folders(in: sender)
        guard !paths.isEmpty else { return false }
        onDropFolders?(paths.map { FilePath($0) })
        return true
    }
}
