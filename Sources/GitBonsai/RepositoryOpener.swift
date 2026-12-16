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
        panel.beginSheetModal(for: window) { response in
            guard response == .OK else { return }
            open(panel.urls.map { FilePath($0.path) })
        }
    }

    /// Asks for the folder of a new repository; the panel can create one.
    func chooseNewRepositoryFolder(for window: NSWindow, then create: @escaping (FilePath) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "repository.new.prompt", defaultValue: "Create Repository", bundle: .module, comment: "The confirm button of the panel that picks the folder of a new repository.")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            create(FilePath(url.path))
        }
    }

    func reportCreateFailure(_ error: Error, folder: FilePath, on window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = String(localized: "repository.new.failedTitle", defaultValue: "Couldn't create the Repository", bundle: .module)
        let detail = (error as? GitError)?.summary.plain ?? error.localizedDescription
        alert.informativeText = String(localized: "repository.new.failedInfo", defaultValue: "git init failed in \(folder.abbreviated): \(detail)", bundle: .module)
        alert.beginSheetModal(for: window)
    }

    func reportNotARepository(_ path: FilePath, on window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = String(localized: "repository.open.notRepositoryTitle", defaultValue: "Not a Git Repository", bundle: .module)
        alert.informativeText = String(localized: "repository.open.notRepositoryInfo", defaultValue: "\(path.abbreviated) isn't inside a repository.", bundle: .module)
        alert.beginSheetModal(for: window)
    }
}
