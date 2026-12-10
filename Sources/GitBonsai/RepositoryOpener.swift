import GitBonsaiCore
import System
import AppKit
import GitEngine

/// Turns chosen or dropped folders into repository roots: a folder inside a repository stands for that repository.
@MainActor
struct RepositoryOpener {
    let settings: AppSettings

    /// Resolves all folders at once and returns their worktrees in the order of `paths`, with nil for a folder outside any repository.
    func worktrees(containing paths: [FilePath]) async -> [Worktree?] {
        let gitPath = settings.gitExecutable
        return await withTaskGroup(of: (Int, Worktree?).self) { group in
            for (index, path) in paths.enumerated() {
                group.addTask { (index, try? await Worktree.open(containing: path, gitPath: gitPath)) }
            }
            var worktrees = [Worktree?](repeating: nil, count: paths.count)
            for await (index, worktree) in group { worktrees[index] = worktree }
            return worktrees
        }
    }

    /// Asks for one or more folders in a sheet and hands them on once the user confirms.
    func chooseFolders(for window: NSWindow, then open: @escaping ([FilePath]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "repository.open.prompt", defaultValue: "Open", bundle: .module, comment: "The open panel's confirm button.")
        panel.message = String(localized: "repository.open.message", defaultValue: "Choose a repository folder. A subfolder is enough.", bundle: .module)
        panel.beginSheetModal(for: window) { response in
            guard response == .OK else { return }
            open(panel.urls.map { FilePath($0.path) })
        }
    }

    func reportNotARepository(_ path: FilePath, on window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = String(localized: "repository.open.notRepositoryTitle", defaultValue: "Not a Git Repository", bundle: .module)
        alert.informativeText = String(localized: "repository.open.notRepositoryInfo", defaultValue: "\(path.abbreviated) isn't inside a repository.", bundle: .module)
        alert.beginSheetModal(for: window)
    }
}
