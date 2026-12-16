import GitBonsaiCore
import System
import Foundation
import GitEngine

/// The rows of the empty tab in columns, filtered by the search text: the pinned and recently used repositories, then one column per repository folder.
/// Without repository folders the pinned and the recent repositories get a column each.
struct WelcomeList {
    struct Entry: Equatable {
        let path: FilePath
        let name: String
        /// The folder of a recent repository, or the path relative to the repository folder.
        let detail: String
        let branch: String?
        let isOpen: Bool
        /// A linked worktree under its main repository.
        let isWorktree: Bool
        let isFavorite: Bool
    }

    struct Section: Equatable {
        enum Kind: Equatable { case favorites, recents, folder }
        let title: String
        let entries: [Entry]
        let kind: Kind
    }

    /// Each column lists its sections from top to bottom.
    let columns: [[Section]]
    let isFiltered: Bool
    var sections: [Section] { columns.flatMap { $0 } }
    /// Every entry in display order, column by column, which is the order the arrow keys walk.
    var entries: [Entry] { sections.flatMap(\.entries) }

    /// Whether every entry shows, so favourites can be reordered by dragging.
    let isUnfiltered: Bool

    init(favorites: [FilePath], recents: [FilePath], folders: [RepositoryDiscoveryStore.Folder], openPaths: Set<FilePath>, filter: String, recentLimit: Int) {
        let query = filter.trimmingCharacters(in: .whitespaces)
        isUnfiltered = query.isEmpty
        func matches(_ entry: Entry) -> Bool {
            query.isEmpty || entry.name.localizedStandardContains(query) || entry.detail.localizedStandardContains(query) || (entry.branch?.localizedStandardContains(query) ?? false)
        }
        let pinned = Set(favorites)
        func standalone(_ path: FilePath) -> Entry {
            Entry(path: path, name: path.name, detail: path.removingLastComponent().abbreviated, branch: RepositoryDiscovery.branch(ofWorkingTree: path), isOpen: openPaths.contains(path), isWorktree: false, isFavorite: pinned.contains(path))
        }
        var personal: [Section] = []
        let shownFavorites = favorites.map(standalone).filter(matches)
        if !shownFavorites.isEmpty { personal.append(Section(title: String(localized: "welcome.section.favorites", defaultValue: "Favourites", bundle: .module, comment: "Welcome page section of pinned repositories."), entries: shownFavorites, kind: .favorites)) }
        // A pinned repository shows once, under Favourites.
        let shownRecents = Array(recents.filter { !pinned.contains($0) }.map(standalone).filter(matches).prefix(recentLimit))
        personal.append(Section(title: String(localized: "welcome.section.recent", defaultValue: "Recent", bundle: .module, comment: "Welcome page section of recently opened repositories."), entries: shownRecents, kind: .recents))

        var folderColumns: [[Section]] = []
        for folder in folders {
            let root = RealPath.of(folder.path)
            var entries: [Entry] = []
            for repository in folder.repositories {
                let main = Entry(path: repository.path, name: repository.path.name, detail: Self.relative(repository.path, to: root), branch: repository.branch, isOpen: openPaths.contains(repository.path), isWorktree: false, isFavorite: pinned.contains(repository.path))
                let worktrees = repository.worktrees.map { worktree in
                    Entry(path: worktree.path, name: worktree.path.name, detail: Self.relative(worktree.path, to: root), branch: worktree.branch, isOpen: openPaths.contains(worktree.path), isWorktree: true, isFavorite: pinned.contains(worktree.path))
                }
                // A repository stays when it or one of its worktrees matches; its worktrees stay when the repository itself matches.
                let mainMatches = matches(main)
                let shownWorktrees = mainMatches ? worktrees : worktrees.filter(matches)
                guard mainMatches || !shownWorktrees.isEmpty else { continue }
                entries.append(main)
                entries.append(contentsOf: shownWorktrees)
            }
            if !entries.isEmpty || query.isEmpty { folderColumns.append([Section(title: String(localized: "welcome.section.folder", defaultValue: "In \(folder.path.abbreviated)", bundle: .module, comment: "Welcome page section of the repositories found in a folder."), entries: entries, kind: .folder)]) }
        }
        // While filtering, an empty recents group only stays when nothing else matched, to say so.
        let otherMatches = personal.contains { $0.kind == .favorites } || !folderColumns.isEmpty
        if !query.isEmpty, shownRecents.isEmpty, otherMatches { personal.removeAll { $0.kind == .recents } }

        if folders.isEmpty {
            columns = personal.map { [$0] }
        } else {
            columns = (personal.isEmpty ? [] : [personal]) + folderColumns
        }
        isFiltered = !query.isEmpty
    }

    /// Worktrees often live outside the repository folder; those keep their full path.
    private static func relative(_ path: FilePath, to folder: FilePath) -> String {
        var relative = path
        return relative.removePrefix(folder) && !relative.isEmpty ? relative.string : path.abbreviated
    }
}
