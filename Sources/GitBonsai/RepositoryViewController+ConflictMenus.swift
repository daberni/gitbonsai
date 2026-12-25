import Foundation
import GitBonsaiCore
import GitEngine

extension RepositoryViewController {
    /// The menu of conflicted files in the file list: resolving, then opening and comparing; the file list adds its own copy, open and Trash entries.
    /// On one file taking a side is a choice about that file, also when it is resolved already; for several, resolved files keep their text.
    func conflictMenu(for paths: [String], sides: ConflictSides) -> [[MenuEntry]] {
        guard !paths.isEmpty else { return [] }
        let replaceable = paths.count == 1 ? paths : paths.filter(conflictStatus.openConflicts.contains)
        let resolution = resolutionItems(for: paths, replaceable: replaceable, sides: sides)
        let inspection = conflictTools.menuItems(for: paths, sides: sides, status: conflictStatus, prompter: prompter, openConflict: { [weak self] in self?.openConflictFromMenu($0) }, openMergeTool: { [weak conflicts] path in conflicts?.openMergeTool(for: path) })
        return [resolution, inspection]
    }

    /// The menu of the Conflicts section's "Resolve all": every open conflict at once. Files already resolved can only be marked so.
    func resolveAllConflictsMenu() -> [[MenuEntry]] {
        let open = conflictStatus.openConflicts
        let paths = open + conflictStatus.resolvedConflicts
        guard !paths.isEmpty else { return [] }
        let items = resolutionItems(for: paths, replaceable: open, sides: viewModel.state.conflictSides)
        return [items, [conflictTools.logEntry(for: paths, prompter: prompter)]]
    }

    private func resolutionItems(for paths: [String], replaceable: [String], sides: ConflictSides) -> [MenuEntry] {
        let open = paths.filter(conflictStatus.openConflicts.contains)
        return (open.isEmpty ? [] : [mergeWordsItem(for: open)]) + ConflictResolutionUseCase.menuItems(for: paths, replaceable: replaceable, sides: sides, status: conflictStatus) { [weak self] in self?.resolve($0) }
    }

    /// Stages the files as they are, conflict markers included: "Mark as resolved" of "Resolve all" and the banner's menu.
    func markResolved(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        resolve(.markResolved(paths))
    }

    private func resolve(_ resolution: ConflictResolutionUseCase.Resolution) {
        Task {
            do {
                try await conflictResolution.resolve(resolution)
            } catch {
                prompter.report(error, title: LocalizedStringResource("failure.conflict.notResolved", defaultValue: "Conflict not resolved", bundle: .module))
            }
            filesDidChange()
        }
    }

    /// The conflict view's wand for files that need not be open: text conflicts only, as binary ones have no lines to merge.
    private func mergeWordsItem(for paths: [String]) -> MenuEntry {
        let textPaths = paths.filter { !conflictStatus.binary.contains($0) }
        let reason: String? = textPaths.isEmpty ? String(localized: "conflict.menu.binaryReason", defaultValue: "Binary files can only take one side or be deleted", bundle: .module) : nil
        var item = MenuEntry.action(LocalizedStringResource("conflict.menu.mergeSimple", defaultValue: "Merge simple Conflicts", bundle: .module, comment: "Merges conflicts word by word where both sides changed different words of the same lines, in the chosen files"), disabledBecause: reason) { [weak self] in self?.mergeWords(in: textPaths) }
        item.toolTip = String(localized: "conflict.mergeWordsToolTip", defaultValue: "Merge simple conflicts: combines changes of both sides to different words of the same lines", bundle: .module, comment: "Tooltip of the wand button that merges conflicts word by word")
        return item
    }

    private func mergeWords(in paths: [String]) {
        Task {
            do {
                let resolved = try await conflicts.mergeWords(in: paths).count
                prompter.toast(RefString(LocalizedStringResource("conflict.mergeWords.done", defaultValue: "\(resolved) of \(paths.count) files resolved", bundle: .module, comment: "Toast after merging simple conflicts from a menu: files without conflicts left out of the text files merged")))
            } catch {
                prompter.report(error, title: LocalizedStringResource("failure.conflict.notResolved", defaultValue: "Conflict not resolved", bundle: .module))
            }
            filesDidChange()
        }
    }

    private func openConflictFromMenu(_ path: String) {
        detail.files.selectedFiles = [FileSelection(path: path, originalPath: nil, source: .unstaged)]
        showConflict(path)
    }
}
