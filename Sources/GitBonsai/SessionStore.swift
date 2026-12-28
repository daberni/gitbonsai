import GitBonsaiCore
import System
import Foundation
import GitEngine

/// Remembers which repositories were open as tabs and which were used recently, across launches.
@MainActor
final class SessionStore {
    private static let recentLimit = 12
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Most recently used first; folders that no longer exist are left out.
    var recentRepositories: [FilePath] {
        (defaults.stringArray(forKey: "recentRepositories") ?? []).filter { FileManager.default.fileExists(atPath: $0) }.map { FilePath($0) }
    }

    func noteOpened(_ path: FilePath) {
        var recents = (defaults.stringArray(forKey: "recentRepositories") ?? []).filter { $0 != path.string }
        recents.insert(path.string, at: 0)
        defaults.set(Array(recents.prefix(Self.recentLimit)), forKey: "recentRepositories")
    }

    var openTabs: [FilePath] { (defaults.stringArray(forKey: "openTabs") ?? []).map { FilePath($0) } }
    var activeTab: Int { defaults.integer(forKey: "activeTab") }

    func saveTabs(_ paths: [FilePath], active: Int) {
        defaults.set(paths.map(\.string), forKey: "openTabs")
        defaults.set(active, forKey: "activeTab")
    }

    var windowPlacement: WindowPlacement? {
        get { defaults.data(forKey: "windowPlacement").flatMap { try? JSONDecoder().decode(WindowPlacement.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "windowPlacement") }
    }

    /// Widths of the sidebar and the detail panel and whether each is shown, as the user left them; defaults for what was never changed.
    var panelWidths: PanelWidths {
        PanelWidths(
            sidebar: (defaults.object(forKey: "sidebarWidth") as? Double).map { CGFloat($0) } ?? Theme.Sidebar.defaultWidth,
            detail: (defaults.object(forKey: "detailWidth") as? Double).map { CGFloat($0) } ?? Theme.Detail.defaultWidth,
            showsSidebar: defaults.object(forKey: "showsSidebar") as? Bool ?? true,
            showsDetail: defaults.object(forKey: "showsDetail") as? Bool ?? true
        )
    }

    func savePanelWidths(_ widths: PanelWidths) {
        defaults.set(Double(widths.sidebar), forKey: "sidebarWidth")
        defaults.set(Double(widths.detail), forKey: "detailWidth")
        defaults.set(widths.showsSidebar, forKey: "showsSidebar")
        defaults.set(widths.showsDetail, forKey: "showsDetail")
    }

    /// Which sidebar sections and folders of the repository at `path` were collapsed.
    func sidebarState(for path: FilePath) -> OutlineState? {
        sidebarStates.state(for: path.string)
    }

    /// Keeps the states of the repositories still among the recent ones or the open tabs only.
    func saveSidebarState(_ state: OutlineState, for path: FilePath) {
        let known = Set(defaults.stringArray(forKey: "recentRepositories") ?? []).union(openTabs.map(\.string))
        sidebarStates.save(state, for: path.string, keepingOnly: known)
    }

    private var sidebarStates: OutlineStateStore { OutlineStateStore(defaults: defaults, key: "sidebarState") }

}
