import GitBonsaiCore
import System
import Foundation
import GitEngine

/// The rows of the empty tab: the recently used repositories, then one group per repository folder, filtered by the search text.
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
    }

    struct Section: Equatable {
        let title: String
        let entries: [Entry]
        let isRecents: Bool
    }

    let sections: [Section]
    let isFiltered: Bool
    /// Every entry in display order, which is the order the arrow keys walk.
    var entries: [Entry] { sections.flatMap(\.entries) }

    init(recents: [FilePath], folders: [RepositoryDiscoveryStore.Folder], openPaths: Set<FilePath>, filter: String, recentLimit: Int) {
        let query = filter.trimmingCharacters(in: .whitespaces)
        func matches(_ entry: Entry) -> Bool {
            query.isEmpty || entry.name.localizedStandardContains(query) || entry.detail.localizedStandardContains(query) || (entry.branch?.localizedStandardContains(query) ?? false)
        }
        var sections: [Section] = []
        let recentEntries = recents.map { path in
            Entry(path: path, name: path.name, detail: path.removingLastComponent().abbreviated, branch: RepositoryDiscovery.branch(ofWorkingTree: path), isOpen: openPaths.contains(path), isWorktree: false)
        }
        let shownRecents = Array(recentEntries.filter(matches).prefix(recentLimit))
        sections.append(Section(title: String(localized: "welcome.section.recent", defaultValue: "Recent", bundle: .module, comment: "Welcome page section of recently opened repositories."), entries: shownRecents, isRecents: true))
        for folder in folders {
            let root = RealPath.of(folder.path)
            var entries: [Entry] = []
            for repository in folder.repositories {
                let main = Entry(path: repository.path, name: repository.path.name, detail: Self.relative(repository.path, to: root), branch: repository.branch, isOpen: openPaths.contains(repository.path), isWorktree: false)
                let worktrees = repository.worktrees.map { worktree in
                    Entry(path: worktree.path, name: worktree.path.name, detail: Self.relative(worktree.path, to: root), branch: worktree.branch, isOpen: openPaths.contains(worktree.path), isWorktree: true)
                }
                // A repository stays when it or one of its worktrees matches; its worktrees stay when the repository itself matches.
                let mainMatches = matches(main)
                let shownWorktrees = mainMatches ? worktrees : worktrees.filter(matches)
                guard mainMatches || !shownWorktrees.isEmpty else { continue }
                entries.append(main)
                entries.append(contentsOf: shownWorktrees)
            }
            if !entries.isEmpty || query.isEmpty { sections.append(Section(title: String(localized: "welcome.section.folder", defaultValue: "In \(folder.path.abbreviated)", bundle: .module, comment: "Welcome page section of the repositories found in a folder."), entries: entries, isRecents: false)) }
        }
        // While filtering, an empty recents group only stays when nothing else matched, to say so.
        if !query.isEmpty, shownRecents.isEmpty, sections.count > 1 { sections.removeFirst() }
        self.sections = sections
        isFiltered = !query.isEmpty
    }

    /// Worktrees often live outside the repository folder; those keep their full path.
    private static func relative(_ path: FilePath, to folder: FilePath) -> String {
        var relative = path
        return relative.removePrefix(folder) && !relative.isEmpty ? relative.string : path.abbreviated
    }
}
