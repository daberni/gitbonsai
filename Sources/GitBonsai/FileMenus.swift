import Foundation
import GitBonsaiCore
import GitEngine

/// A file a file menu acts on: where it is shown and what happened to it; nil for an untracked file.
struct FileTarget {
    let selection: FileSelection
    let state: FileState?
}

@MainActor
final class FileMenus {
    private let copy: CopyCommands
    private let context: TabContext
    private let staging: StagingUseCase
    private let ignoring: IgnoreFilesUseCase
    private let history: FileHistoryWindows
    private let restoration: RestoreFilesUseCase
    private let reversion: RevertFileChangesUseCase
    private let conflictMenu: @MainActor ([String]) -> [[MenuEntry]]
    private let edit: @MainActor (FileSelection) -> Void
    private let reportOpenError: @MainActor (Error) -> Void

    init(context: TabContext, copy: CopyCommands, staging: StagingUseCase, ignoring: IgnoreFilesUseCase, history: FileHistoryWindows, restoration: RestoreFilesUseCase, reversion: RevertFileChangesUseCase, conflictMenu: @escaping @MainActor ([String]) -> [[MenuEntry]], edit: @escaping @MainActor (FileSelection) -> Void, reportOpenError: @escaping @MainActor (Error) -> Void) {
        self.copy = copy
        self.context = context
        self.staging = staging
        self.ignoring = ignoring
        self.history = history
        self.restoration = restoration
        self.reversion = reversion
        self.conflictMenu = conflictMenu
        self.edit = edit
        self.reportOpenError = reportOpenError
    }

    /// The entries in groups: index operations (working directory only), history and blame, external apps, copying, and what rewrites the files.
    /// Every entry acts on all `files` at once. For one file, entries that need it on disk are left out when it is not there; for several, an entry that does not fit every file stays visible, disabled, with the reason as its tooltip.
    /// Conflicted files alone get the conflict entries in place of the index operations.
    func fileMenu(for files: [FileTarget]) -> [[MenuEntry]] {
        guard !files.isEmpty else { return [] }
        let selections = files.map(\.selection)
        let first = files.allSatisfy { $0.state == .unmerged } ? conflictMenu(selections.map(\.path)) : [staging.indexItems(files) + ignoring.menuEntries(for: selections)]
        return first + [history.menuItems(selections), openItems(files), copy.fileItems(selections, state: context.model.state), rewriteItems(files)]
    }

    private func openItems(_ files: [FileTarget]) -> [MenuEntry] {
        let selections = files.map(\.selection)
        let worktree = context.repositoryContext.worktree
        let urls = selections.map { worktree.url(of: $0.path) }
        let onDisk = urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
        var items = diffToolItems(files)
        if files.count == 1, !onDisk { return items }
        items += editItems(files)
        let missing: String? = onDisk ? nil : String(localized: "files.menu.notAllOnDisk", defaultValue: "Not every selected file is in the working directory", bundle: .module)
        let editor = ExternalApps.editor(settings: context.settings)?.app.name
        let editorTitle: LocalizedStringResource = editor.map { editor -> LocalizedStringResource in LocalizedStringResource("files.menu.openIn", defaultValue: "Open in \(editor)", bundle: .module) } ?? LocalizedStringResource("command.openEditor.title", defaultValue: "Open in editor", bundle: .module)
        items.append(MenuEntry.action(editorTitle, disabledBecause: missing) { [weak self] in
            urls.forEach { self?.openInEditor($0) }
        })
        items.append(MenuEntry.action(LocalizedStringResource("files.menu.openDefaultApp", defaultValue: "Open with default app", bundle: .module), disabledBecause: missing) { urls.forEach { ExternalApps.openWithDefaultApp($0) } })
        items.append(MenuEntry.action(LocalizedStringResource("common.showInFinder", defaultValue: "Show in Finder", bundle: .module), disabledBecause: missing) { ExternalApps.reveal(urls) })
        return items
    }

    /// Files of the working directory only; a conflict is edited in the merge window.
    private func editItems(_ files: [FileTarget]) -> [MenuEntry] {
        guard files.contains(where: { $0.selection.isStageable && $0.state != .unmerged }) else { return [] }
        let reason = files.count == 1 ? nil : CommandRules.Blocker.notEditable.reason.text
        return [.action(CommandSpec.editFile.title, disabledBecause: reason) { [edit] in edit(files[0].selection) }]
    }

    private func diffToolItems(_ files: [FileTarget]) -> [MenuEntry] {
        let title = LocalizedStringResource("files.menu.openDiffTool", defaultValue: "Open in diff tool", bundle: .module)
        guard files.count == 1, let file = files.first else {
            let reason = String(localized: "files.menu.oneAtATime", defaultValue: "The diff tool opens one file at a time", bundle: .module)
            return [.action(title, disabledBecause: reason) {}]
        }
        guard file.state != .unmerged else { return [] }
        // git difftool cannot compare with git's automatic merge.
        if case .commit(_, .automaticMerge) = file.selection.source { return [] }
        return [MenuEntry(title) { [weak self] in self?.openDiffTool(file.selection) }]
    }

    private func openDiffTool(_ selection: FileSelection) {
        let worktree = context.repositoryContext.worktree
        let prompter = context.prompter
        Task {
            guard await DiffTools.isConfigured(in: worktree) else {
                let notice = Confirmation<Never>(title: LocalizedStringResource("files.diffTool.missingTitle", defaultValue: "No Diff Tool Set Up", bundle: .module), info: LocalizedStringResource("files.diffTool.missingInfo", defaultValue: "Git doesn’t know which program to show diffs with. Set one, for example with “git config --global diff.tool opendiff”.", bundle: .module), buttons: [.ok])
                _ = await prompter.confirm(notice)
                return
            }
            do {
                try await DiffTools.run(for: selection.path, originalPath: selection.originalPath, of: selection.source, in: worktree)
            } catch {
                prompter.report(error, title: LocalizedStringResource("failure.file.diffToolNotStarted", defaultValue: "Couldn’t Start Diff Tool", bundle: .module))
            }
        }
    }

    private func rewriteItems(_ files: [FileTarget]) -> [MenuEntry] {
        let selections = files.map(\.selection)
        let commits = selections.compactMap { selection -> Commit? in
            if case .commit(let commit, .firstParent) = selection.source { return commit }
            return nil
        }
        guard let commit = commits.first else { return [] }
        let oneCommit = commits.count == selections.count && commits.allSatisfy { $0.id == commit.id }
        let reason = oneCommit ? nil : String(localized: "files.menu.differentCommits", defaultValue: "The selected files belong to different Commits", bundle: .module)
        return [restoration.menuEntry(for: files, commit: commit, disabledBecause: reason), reversion.menuEntry(for: selections, commit: commit, disabledBecause: reason)]
    }

    /// The same default editor as the command bar's "Open in editor"; without any editor the system's default app.
    private func openInEditor(_ file: URL) {
        guard let editor = ExternalApps.editor(settings: context.settings) else { return ExternalApps.openWithDefaultApp(file) }
        ExternalApps.open(file, in: editor.app, at: editor.url) { [reportOpenError] error in
            if let error { reportOpenError(error) }
        }
    }
}
