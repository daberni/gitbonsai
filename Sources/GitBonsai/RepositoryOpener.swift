import GitBonsaiCore
import System
import AppKit
import GitEngine

/// Turns chosen or dropped folders into repository roots: a folder inside a repository stands for that repository.
@MainActor
struct RepositoryOpener {
    let settings: AppSettings

    /// A folder to open and the worktree that contains it, or why git cannot open it.
    struct Folder {
        let path: FilePath
        let worktree: Result<Worktree, any Error>

        var error: (any Error)? {
            if case .failure(let error) = worktree { error } else { nil }
        }
    }

    /// Resolves all folders at once, in the order of `paths`.
    func resolve(_ paths: [FilePath]) async -> [Folder] {
        let gitPath = settings.gitExecutable
        return await withTaskGroup(of: (Int, Folder).self) { group in
            for (index, path) in paths.enumerated() {
                // `Result` instead of a `do`/`catch` that returns from both branches: Swift 6.4.4 loses the index with that in optimized builds.
                group.addTask { (index, Folder(path: path, worktree: await Result { try await Worktree.open(containing: path, gitPath: gitPath) })) }
            }
            var folders: [(Int, Folder)] = []
            for await folder in group { folders.append(folder) }
            return folders.sorted { $0.0 < $1.0 }.map(\.1)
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

    /// One alert names every folder that could not be opened and why.
    func reportFailures(_ failures: [(path: FilePath, error: any Error)], on window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = String(localized: "repository.open.failedTitle", defaultValue: "\(failures.count) folders couldn't be opened", bundle: .module)
        alert.informativeText = failures.map { path, error in
            Self.knownReason(error, folder: path) ?? String(localized: "repository.open.failedInfo", defaultValue: "\(path.abbreviated): \(Self.details(error))", bundle: .module, comment: "A folder that could not be opened; the arguments are its path and git's error output")
        }.joined(separator: "\n\n")
        alert.beginSheetModal(for: window)
    }

    /// What the tab of a folder that could not be opened shows; a click on its button tries again.
    static func placeholder(for error: any Error, folder: FilePath) -> EmptyStateView.Content {
        let known = knownReason(error, folder: folder)
        let reason = known ?? details(error)
        let retry = EmptyStateView.Content.Action(title: String(localized: "diff.failed.retry", defaultValue: "Retry", bundle: .module), identifier: "tab.retry")
        return EmptyStateView.Content(title: String(localized: "window.tabs.unopenedTitle", defaultValue: "The repository couldn't be opened", bundle: .module, comment: "In a tab whose folder could not be opened, above the reason"), detail: reason.split(whereSeparator: \.isNewline).map(String.init), detailIsCode: known == nil, toolTip: reason, action: retry)
    }

    /// A sentence of the app's own; nil where git's words say it.
    private static func knownReason(_ error: any Error, folder: FilePath) -> String? {
        if error is MissingWorkingDirectory { return String(localized: "repository.open.missingInfo", defaultValue: "\(folder.abbreviated) no longer exists.", bundle: .module) }
        if (error as? GitError)?.kind == .notARepository { return String(localized: "repository.open.notRepositoryInfo", defaultValue: "\(folder.abbreviated) isn't inside a repository.", bundle: .module) }
        return nil
    }

    private static func details(_ error: any Error) -> String {
        (error as? GitError)?.details ?? error.localizedDescription
    }
}
