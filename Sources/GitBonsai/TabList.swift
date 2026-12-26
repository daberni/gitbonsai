import GitBonsaiCore
import System
import AppKit

/// One tab of the window: a repository, the welcome view until one is chosen, or a saved folder that could not be opened.
@MainActor
final class WindowTab {
    enum Content {
        case repository(RepositoryViewController)
        case welcome(WelcomeView)
        case unopened(FilePath, EmptyStateView)
    }

    let content: Content
    var isLoaded: Bool

    init(_ content: Content) {
        self.content = content
        if case .repository = content { isLoaded = false } else { isLoaded = true }
    }

    var repository: RepositoryViewController? { if case .repository(let controller) = content { controller } else { nil } }
    var welcome: WelcomeView? { if case .welcome(let view) = content { view } else { nil } }

    /// The folder the tab stands for; nil for the welcome tab.
    var path: FilePath? {
        switch content {
        case .repository(let controller): controller.repositoryPath
        case .welcome: nil
        case .unopened(let path, _): path
        }
    }

    var title: String {
        switch content {
        case .repository(let controller): controller.name
        case .welcome: String(localized: "window.tabs.untitled", defaultValue: "New tab", bundle: .module)
        case .unopened(let path, _): path.name
        }
    }

    var view: NSView {
        switch content {
        case .repository(let controller): controller.view
        case .welcome(let view): view
        case .unopened(_, let view): view
        }
    }

    var barItem: TabBarView.Item {
        var item = TabBarView.Item(title: title, toolTip: path?.abbreviated)
        if case .unopened = content { item.hasFailed = true }
        item.isFetching = repository?.isFetching ?? false
        item.fetchProgress = repository?.fetchProgress
        return item
    }
}

/// The tabs of the window in their order and which one is active.
@MainActor
struct TabList {
    private(set) var tabs: [WindowTab] = []
    private(set) var activeIndex = 0

    var count: Int { tabs.count }
    var isEmpty: Bool { tabs.isEmpty }
    var indices: Range<Int> { tabs.indices }
    var active: WindowTab? { tabs.indices.contains(activeIndex) ? tabs[activeIndex] : nil }

    subscript(index: Int) -> WindowTab { tabs[index] }

    func index(of tab: WindowTab) -> Int? {
        tabs.firstIndex { $0 === tab }
    }

    func index(showing path: FilePath) -> Int? {
        tabs.firstIndex { $0.path == path }
    }

    var repositoryPaths: Set<FilePath> { Set(tabs.compactMap { $0.repository?.repositoryPath }) }

    var welcomeIndex: Int? { tabs.firstIndex { $0.welcome != nil } }

    /// Makes the tab at `index` the active one and returns it.
    mutating func activate(_ index: Int) -> WindowTab? {
        guard tabs.indices.contains(index) else { return nil }
        activeIndex = index
        return tabs[index]
    }

    mutating func replace(at index: Int, with tab: WindowTab) {
        tabs[index] = tab
    }

    mutating func append(_ tab: WindowTab) -> Int {
        tabs.append(tab)
        return tabs.count - 1
    }

    /// An empty active tab is reused, like a new tab in a browser.
    mutating func add(_ tab: WindowTab) -> Int {
        if active?.welcome != nil {
            tabs[activeIndex] = tab
            return activeIndex
        }
        return append(tab)
    }

    /// Puts the tab back at `index`, or at the end when fewer tabs are left; an empty active tab is replaced as in `add`.
    mutating func insert(_ tab: WindowTab, at index: Int) -> Int {
        if active?.welcome != nil { return add(tab) }
        let place = min(max(index, 0), tabs.count)
        tabs.insert(tab, at: place)
        if place <= activeIndex, tabs.count > 1 { activeIndex += 1 }
        return place
    }

    /// Swaps the two tabs; the active tab stays active at its new place.
    mutating func move(from: Int, to: Int) -> Bool {
        guard tabs.indices.contains(from), tabs.indices.contains(to) else { return false }
        tabs.swapAt(from, to)
        if activeIndex == from { activeIndex = to } else if activeIndex == to { activeIndex = from }
        return true
    }

    /// Removes the tab and returns the index of the tab to activate next, or nil when no tab is left.
    mutating func remove(at index: Int) -> Int? {
        tabs.remove(at: index)
        guard !tabs.isEmpty else { return nil }
        return index < activeIndex ? activeIndex - 1 : min(activeIndex, tabs.count - 1)
    }

    var barItems: [TabBarView.Item] {
        tabs.map(\.barItem)
    }

    /// The folders to restore next launch and the active one among them; welcome tabs are not saved.
    var session: (paths: [FilePath], active: Int) {
        let savedIndices = tabs.indices.filter { tabs[$0].path != nil }
        let paths = savedIndices.compactMap { tabs[$0].path }
        return (paths, savedIndices.firstIndex(of: activeIndex) ?? 0)
    }
}
